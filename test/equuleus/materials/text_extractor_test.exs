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

  test "extract/1 cleans up the EPUB temp directory after extraction" do
    path = tmp_path(".epub")

    {:ok, {_name, epub_binary}} =
      :zip.create(
        ~c"book.epub",
        [{~c"OEBPS/page.xhtml", "<html><body><p>Hi.</p></body></html>"}],
        [:memory]
      )

    File.write!(path, epub_binary)

    before =
      System.tmp_dir!()
      |> File.ls!()
      |> Enum.filter(&String.starts_with?(&1, "equuleus-epub-"))
      |> MapSet.new()

    assert {:ok, _} = TextExtractor.extract(path)

    after_dirs =
      System.tmp_dir!()
      |> File.ls!()
      |> Enum.filter(&String.starts_with?(&1, "equuleus-epub-"))
      |> MapSet.new()

    assert MapSet.equal?(before, after_dirs)
  end

  test "extract/1 returns an error for a malformed .epub" do
    path = tmp_path(".epub")
    File.write!(path, "not a zip archive")

    assert {:error, message} = TextExtractor.extract(path)
    assert message =~ "Couldn't read EPUB"
  end

  test "extract/1 returns an error for unsupported file types" do
    path = tmp_path(".docx")
    File.write!(path, "irrelevant")

    assert {:error, message} = TextExtractor.extract(path)
    assert message =~ "Unsupported file type"
  end

  # A hand-written minimal PDF (no xref table needed — poppler falls back to
  # a linear scan) with a single page of text, enough to exercise pdftotext
  # without a binary fixture file.
  defp minimal_pdf do
    """
    %PDF-1.1
    1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj
    2 0 obj << /Type /Pages /Kids [3 0 R] /Count 1 >> endobj
    3 0 obj << /Type /Page /Parent 2 0 R /Resources << /Font << /F1 4 0 R >> >> /MediaBox [0 0 200 200] /Contents 5 0 R >> endobj
    4 0 obj << /Type /Font /Subtype /Type1 /BaseFont /Helvetica >> endobj
    5 0 obj << /Length 44 >>
    stream
    BT /F1 24 Tf 20 100 Td (Hello PDF) Tj ET
    endstream
    endobj
    trailer << /Root 1 0 R /Size 6 >>
    %%EOF
    """
  end

  test "extract/1 extracts text from a .pdf via pdftotext" do
    path = tmp_path(".pdf")
    File.write!(path, minimal_pdf())

    assert {:ok, text} = TextExtractor.extract(path)
    assert text =~ "Hello PDF"
  end

  test "extract/1 returns an error for a malformed .pdf" do
    path = tmp_path(".pdf")
    File.write!(path, "not actually a pdf")

    assert {:error, message} = TextExtractor.extract(path)
    assert message =~ "pdftotext failed"
  end

  test "pdftotext_available?/0 reflects whether pdftotext is on PATH" do
    assert TextExtractor.pdftotext_available?() == (System.find_executable("pdftotext") != nil)
  end

  test "extract/1 surfaces an actionable error when pdftotext isn't on PATH" do
    path = tmp_path(".pdf")
    File.write!(path, minimal_pdf())

    original_path = System.get_env("PATH")
    System.put_env("PATH", "")

    try do
      assert {:error, message} = TextExtractor.extract(path)
      assert message =~ "pdftotext isn't installed"
      assert message =~ "poppler"
    after
      System.put_env("PATH", original_path)
    end
  end
end
