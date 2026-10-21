defmodule Equuleus.Materials.TextExtractor do
  @moduledoc """
  Extracts plain text from an uploaded material file, dispatching on
  extension. `.txt`/`.md` are read as-is; `.epub` is unzipped to a temp
  directory (Erlang's built-in `:zip`, no extra dependency) and its XHTML
  content pages are processed one at a time via Floki; `.pdf` shells out to
  `pdftotext` (poppler — not a hex dependency, must be installed separately).
  """

  @doc "Extracts text from `file_path`, dispatching on its extension. Returns `{:ok, text} | {:error, reason}`."
  def extract(file_path) do
    file_path
    |> Path.extname()
    |> String.downcase()
    |> do_extract(file_path)
  end

  @pdftotext_missing_message """
  pdftotext isn't installed (required for PDF ingestion). Install poppler: \
  macOS: `brew install poppler`; Debian/Ubuntu: `apt install poppler-utils`; \
  other Linux: install your distro's `poppler-utils` package; Windows: install \
  a poppler build (e.g. https://github.com/oschwartz10612/poppler-windows) and \
  add its `bin/` directory to PATH.\
  """

  @doc """
  Returns `true` if `pdftotext` (poppler) is installed and resolvable on
  `PATH`. Used by onboarding/settings to check before enabling PDF ingestion —
  see `extract_pdf/1` for what happens if a PDF is extracted anyway without
  it installed.
  """
  def pdftotext_available?, do: System.find_executable("pdftotext") != nil

  @doc """
  Human-readable, per-OS install guidance for `pdftotext` (poppler), for
  onboarding and other UI surfaces.
  """
  @spec pdftotext_install_hint() :: String.t()
  def pdftotext_install_hint, do: String.trim(@pdftotext_missing_message)

  defp do_extract(ext, file_path) when ext in [".txt", ".md"], do: File.read(file_path)
  defp do_extract(".epub", file_path), do: extract_epub(file_path)
  defp do_extract(".pdf", file_path), do: extract_pdf(file_path)
  defp do_extract(ext, _file_path), do: {:error, "Unsupported file type: #{ext}"}

  defp extract_pdf(file_path) do
    case System.cmd("pdftotext", [file_path, "-"], stderr_to_stdout: true) do
      {text, 0} -> {:ok, text}
      {output, _status} -> {:error, "pdftotext failed: #{String.trim(output)}"}
    end
  rescue
    # `System.cmd/3` raises `ErlangError` (wrapping `:enoent`) rather than
    # returning `{:error, :enoent}` when the executable can't be found on
    # `PATH` — surface that specific case with an actionable install message
    # instead of the raw Erlang error.
    e in ErlangError ->
      case e do
        %ErlangError{original: :enoent} -> {:error, @pdftotext_missing_message}
        _ -> {:error, "pdftotext isn't installed: #{Exception.message(e)}"}
      end
  end

  # Unzip to a temp dir and read HTML entries one at a time so a large EPUB
  # never materializes every entry as binaries in the BEAM heap at once
  # (`:zip.unzip(..., [:memory])` + `map_join`).
  defp extract_epub(file_path) do
    with {:ok, tmp_dir} <- make_epub_tmp_dir() do
      try do
        case :zip.unzip(String.to_charlist(file_path), cwd: String.to_charlist(tmp_dir)) do
          {:ok, entries} ->
            entries
            |> Enum.map(&List.to_string/1)
            |> Enum.filter(&html_path?/1)
            |> Enum.sort()
            |> extract_html_files(tmp_dir)

          {:error, reason} ->
            {:error, "Couldn't read EPUB: #{inspect(reason)}"}
        end
      after
        File.rm_rf(tmp_dir)
      end
    end
  end

  defp make_epub_tmp_dir do
    case System.tmp_dir() do
      nil ->
        {:error, "Couldn't read EPUB: no writable temporary directory"}

      base ->
        tmp_dir = Path.join(base, "equuleus-epub-#{System.unique_integer([:positive])}")

        case File.mkdir_p(tmp_dir) do
          :ok -> {:ok, tmp_dir}
          {:error, reason} -> {:error, "Couldn't read EPUB: can't create a temp dir (#{reason})"}
        end
    end
  end

  defp html_path?(path) do
    path |> String.downcase() |> String.ends_with?([".xhtml", ".html", ".htm"])
  end

  defp extract_html_files(paths, tmp_dir) do
    paths
    |> Enum.reduce_while({:ok, []}, fn path, {:ok, texts} ->
      case extract_html_file(tmp_dir, path) do
        {:ok, text} -> {:cont, {:ok, [text | texts]}}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, texts} -> {:ok, texts |> Enum.reverse() |> Enum.join("\n\n")}
      error -> error
    end
  end

  # `:zip.unzip/2` with `cwd:` may return absolute or cwd-relative paths
  # depending on OTP — normalize before reading.
  defp extract_html_file(tmp_dir, path) do
    absolute =
      if Path.type(path) == :absolute, do: path, else: Path.join(tmp_dir, path)

    with {:ok, html} <- File.read(absolute),
         {:ok, document} <- Floki.parse_document(html) do
      {:ok, Floki.text(document, sep: "\n")}
    else
      {:error, reason} ->
        {:error, "Couldn't read EPUB entry #{Path.basename(path)}: #{inspect(reason)}"}
    end
  end
end
