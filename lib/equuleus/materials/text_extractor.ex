defmodule Equuleus.Materials.TextExtractor do
  @moduledoc """
  Extracts plain text from an uploaded material file, dispatching on
  extension. `.txt`/`.md` are read as-is; `.epub` is unzipped in memory
  (Erlang's built-in `:zip`, no extra dependency) and its XHTML content
  pages are concatenated via Floki; `.pdf` shells out to `pdftotext`
  (poppler — not a hex dependency, must be installed separately, see
  `docs/build-plan.md` §2/§7 Phase 4).
  """

  @doc "Extracts text from `file_path`, dispatching on its extension. Returns `{:ok, text} | {:error, reason}`."
  def extract(file_path) do
    file_path
    |> Path.extname()
    |> String.downcase()
    |> do_extract(file_path)
  end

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
    e in ErlangError -> {:error, "pdftotext isn't installed: #{Exception.message(e)}"}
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
