defmodule Equuleus.RAG.FilingExtractorTest do
  use ExUnit.Case, async: true

  alias Equuleus.RAG.FilingExtractor

  test "splits a filing into sections, preferring the heading after the table of contents" do
    html = """
    <html><body>
    <p>TABLE OF CONTENTS</p>
    <p>Item 1. Business 3</p>
    <p>Item 1A. Risk Factors 10</p>
    <p>Item 7. Management's Discussion and Analysis 40</p>
    <p>Item 8. Financial Statements 60</p>
    <h1>PART I</h1>
    <p>Item 1. Business</p>
    <p>We design GPUs.</p>
    <p>Item 1A. Risk Factors</p>
    <p>Our business faces risks.</p>
    <p>Item 7. Management's Discussion and Analysis</p>
    <p>Revenue grew.</p>
    <p>Item 8. Financial Statements</p>
    <p>See notes below.</p>
    </body></html>
    """

    assert [
             %{section: :business, text: "We design GPUs."},
             %{section: :risk_factors, text: "Our business faces risks."},
             %{section: :mdna, text: "Revenue grew."},
             %{section: :financial_statements, text: "See notes below."}
           ] = FilingExtractor.extract_sections(html)
  end

  test "falls back to a single whole-document section when no headings are recognized" do
    html = "<html><body><p>Just some notes.</p><p>Nothing structured here.</p></body></html>"

    assert [%{section: nil, text: text}] = FilingExtractor.extract_sections(html)
    assert text == "Just some notes.\nNothing structured here."
  end

  test "strips script and style content before extracting text" do
    html = """
    <html>
      <head><style>.hidden { display: none; }</style></head>
      <body>
        <script>console.log("noise")</script>
        <p>Actual filing text.</p>
      </body>
    </html>
    """

    assert [%{section: nil, text: "Actual filing text."}] = FilingExtractor.extract_sections(html)
  end

  test "raises when HTML exceeds the shared download size cap" do
    html = String.duplicate("x", 101)

    assert_raise ArgumentError, ~r/filing HTML is 101 bytes/, fn ->
      FilingExtractor.extract_sections(html, max_bytes: 100)
    end
  end
end
