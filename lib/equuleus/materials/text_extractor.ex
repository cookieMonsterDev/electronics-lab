defmodule Equuleus.Materials.TextExtractor do
  @moduledoc """
  Extracts plain text from an uploaded material file, dispatching on
  extension. `.txt`/`.md` are read as-is; `.epub` is unzipped in memory
  (Erlang's built-in `:zip`, no extra dependency) and its XHTML content
  pages are concatenated via Floki; `.pdf` shells out to `pdftotext`
  (poppler — not a hex dependency, must be installed separately).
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

  defp extract_epub(file_path) do
    case :zip.unzip(String.to_charlist(file_path), [:memory]) do
      {:ok, entries} ->
        {:ok,
         entries
         |> Enum.filter(&html_entry?/1)
         |> Enum.sort_by(fn {name, _content} -> name end)
         |> Enum.map_join("\n\n", fn {_name, content} ->
           content |> Floki.parse_document!() |> Floki.text(sep: "\n")
         end)}

      {:error, reason} ->
        {:error, "Couldn't read EPUB: #{inspect(reason)}"}
    end
  end

  defp html_entry?({name, _content}) do
    name |> to_string() |> String.downcase() |> String.ends_with?([".xhtml", ".html", ".htm"])
  end
end
