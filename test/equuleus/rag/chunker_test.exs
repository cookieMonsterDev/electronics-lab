defmodule Equuleus.RAG.ChunkerTest do
  use ExUnit.Case, async: true

  alias Equuleus.RAG.Chunker

  test "chunk_sections/2 splits long section text into overlapping ~650-token chunks" do
    words = Enum.map(1..1200, &"w#{&1}")
    text = Enum.join(words, " ")

    chunks = Chunker.chunk_sections([%{section: :business, text: text}])

    assert length(chunks) == 3
    assert Enum.map(chunks, & &1.position) == [0, 1, 2]
    assert Enum.all?(chunks, &(&1.metadata == %{"section" => "business"}))

    [chunk1, chunk2, chunk3] = chunks
    words1 = String.split(chunk1.text)
    words2 = String.split(chunk2.text)
    words3 = String.split(chunk3.text)

    assert List.first(words1) == "w1"
    assert List.last(words3) == "w1200"
    assert length(words3) == 320

    # Consecutive chunks overlap by the same words at the boundary.
    assert Enum.take(words1, -60) == Enum.take(words2, 60)

    assert chunk1.token_count == 650
    assert chunk3.token_count == 416
  end

  test "chunk_sections/2 keeps a short section as a single chunk and preserves a nil section" do
    chunks = Chunker.chunk_sections([%{section: nil, text: "Just a short chunk of text."}])

    assert [%{text: "Just a short chunk of text.", metadata: %{}, position: 0}] = chunks
  end

  test "chunk_sections/2 numbers positions across multiple sections" do
    long_text = 1..600 |> Enum.map(&"tok#{&1}") |> Enum.join(" ")

    chunks =
      Chunker.chunk_sections([
        %{section: :business, text: "short business section"},
        %{section: :risk_factors, text: long_text}
      ])

    assert Enum.map(chunks, & &1.position) == Enum.to_list(0..(length(chunks) - 1))
    assert Enum.at(chunks, 0).metadata == %{"section" => "business"}
    assert Enum.at(chunks, 1).metadata == %{"section" => "risk_factors"}
  end
end
