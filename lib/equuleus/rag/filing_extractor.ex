defmodule Equuleus.RAG.FilingExtractor do
  @moduledoc """
  Splits a 10-K/10-Q filing's HTML into named sections (Business, Risk
  Factors, MD&A, Financial Statements) so downstream chunks can carry a
  `:section` tag the agent can filter or cite by.

  SEC filing HTML has no consistent semantic structure — headings are
  rendered as bold/underlined runs, not `<h1>`/`<h2>` tags — so sections are
  located by matching each item's heading text and taking its *last*
  occurrence in the document. The first occurrence is almost always the
  table of contents, which references every item near the top; the real
  heading follows it. Falls back to a single `nil`-section covering the
  whole document when no recognizable heading is found at all (irregular
  formatting, amendments, etc.), so the pipeline still has something to
  chunk.
  """

  alias Equuleus.HttpUtils

  @section_patterns [
    business: ~r/^Item\s*1\.?\s*Business\b/i,
    risk_factors: ~r/^Item\s*1A\.?\s*Risk\s*Factors\b/i,
    mdna: ~r/^Item\s*7\.?\s*Management.{0,2}s\s*Discussion\s*and\s*Analysis\b/i,
    financial_statements: ~r/^Item\s*8\.?\s*Financial\s*Statements\b/i
  ]

  @max_heading_length 120

  @doc """
  Extracts plain text from `html` and splits it into sections, in document
  order. Returns `[%{section: atom() | nil, text: String.t()}]`.

  Raises `ArgumentError` when `html` exceeds `:max_bytes` (default
  `HttpUtils.default_max_body_bytes/0`), so Floki never builds a tree for
  a pathological input that somehow bypassed the HTTP-layer check.
  """
  def extract_sections(html, opts \\ []) when is_binary(html) do
    size = byte_size(html)
    max_html_bytes = Keyword.get(opts, :max_bytes, HttpUtils.default_max_body_bytes())

    if size > max_html_bytes do
      raise ArgumentError,
            "filing HTML is #{size} bytes; max is #{max_html_bytes}"
    end

    lines = html_to_lines(html)

    case section_boundaries(lines) do
      [] -> [%{section: nil, text: Enum.join(lines, "\n")}]
      boundaries -> split_at_boundaries(lines, boundaries)
    end
  end

  # Parse → text → lines in one pass so the Floki tree is not retained
  # alongside a second full copy of the document text.
  defp html_to_lines(html) do
    html
    |> Floki.parse_document!()
    |> Floki.filter_out("script, style, head")
    |> Floki.text(sep: "\n")
    |> String.split("\n")
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
  end

  defp section_boundaries(lines) do
    indexed = Enum.with_index(lines)

    @section_patterns
    |> Enum.map(fn {name, pattern} -> {name, last_matching_index(indexed, pattern)} end)
    |> Enum.filter(fn {_name, index} -> index end)
    |> Enum.sort_by(&elem(&1, 1))
  end

  defp last_matching_index(indexed, pattern) do
    indexed
    |> Enum.filter(fn {line, _i} ->
      String.length(line) <= @max_heading_length and line =~ pattern
    end)
    |> List.last()
    |> case do
      {_line, index} -> index
      nil -> nil
    end
  end

  defp split_at_boundaries(lines, boundaries) do
    line_count = length(lines)

    boundaries
    |> Enum.with_index()
    |> Enum.map(fn {{name, start_index}, i} ->
      end_index =
        case Enum.at(boundaries, i + 1) do
          {_next_name, next_index} -> next_index
          nil -> line_count
        end

      text =
        lines
        |> Enum.slice((start_index + 1)..(end_index - 1)//1)
        |> Enum.join("\n")

      %{section: name, text: text}
    end)
    |> Enum.reject(&(&1.text == ""))
  end
end
