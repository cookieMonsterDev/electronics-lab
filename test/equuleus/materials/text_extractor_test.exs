defmodule Equuleus.Materials.TextExtractorTest do
  use ExUnit.Case, async: true

  alias Equuleus.Materials.TextExtractor

  defp tmp_path(extension) do
    Path.join(
      System.tmp_dir!(),
      "text-extractor-#{System.unique_integer([:positive])}#{extension}"
    )
  end

  test "extract/1 reads .txt files as-is" do
    path = tmp_path(".txt")
    File.write!(path, "Plain text content.")

    assert {:ok, "Plain text content."} = TextExtractor.extract(path)
  end

  test "extract/1 reads .md files as-is" do
    path = tmp_path(".md")
    File.write!(path, "# Heading\n\nSome markdown.")

    assert {:ok, "# Heading\n\nSome markdown."} = TextExtractor.extract(path)
  end

  test "extract/1 extracts and orders text from an .epub's XHTML pages" do
    path = tmp_path(".epub")

    {:ok, {_name, epub_binary}} =
      :zip.create(
        ~c"book.epub",
        [
          {~c"OEBPS/chapter2.xhtml", "<html><body><p>Chapter two.</p></body></html>"},
          {~c"OEBPS/chapter1.xhtml", "<html><body><p>Chapter one.</p></body></html>"},
          {~c"mimetype", "application/epub+zip"}
        ],
        [:memory]
      )

    File.write!(path, epub_binary)

    assert {:ok, text} = TextExtractor.extract(path)
    assert text =~ "Chapter one."
    assert text =~ "Chapter two."
    assert String.trim(text) |> String.split("\n\n") == ["Chapter one.", "Chapter two."]
  end

  test "extract/1 returns an error for unsupported file types" do
    path = tmp_path(".docx")
    File.write!(path, "irrelevant")

    assert {:error, message} = TextExtractor.extract(path)
    assert message =~ "Unsupported file type"
  end

  test "extract/1 returns an error for .pdf (not yet supported)" do
    path = tmp_path(".pdf")
    File.write!(path, "irrelevant")

    assert {:error, message} = TextExtractor.extract(path)
    assert message =~ "PDF extraction isn't supported yet"
  end
end
