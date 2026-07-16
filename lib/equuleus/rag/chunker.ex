defmodule Equuleus.RAG.Chunker do
  @moduledoc """
  Splits section text into ~500-800 token chunks with a 10-15% overlap, so
  each chunk carries enough surrounding context for embedding/retrieval
  without stretching past a useful window.

  There's no tokenizer dependency in this app, so token counts are
  estimated (~1.3 tokens per word, the common rule of thumb for English
  prose) rather than computed exactly — good enough for sizing chunks and
  the `token_count` bookkeeping column, not for billing.
  """

  @target_tokens 650
  @overlap_ratio 0.12
  @tokens_per_word 1.3

  @doc """
  Chunks a list of `%{section: atom() | nil, text: String.t()}` sections
  (as returned by `Equuleus.RAG.FilingExtractor.extract_sections/1`, or a
  single `[%{section: nil, text: whole_text}]` for non-filing sources) into
  `%{text: String.t(), token_count: pos_integer(), metadata: map(),
  position: non_neg_integer()}` chunks, numbered across the whole document.
  """
  def chunk_sections(sections, opts \\ []) do
    sections
    |> Enum.flat_map(&chunk_section(&1, opts))
    |> Enum.with_index()
    |> Enum.map(fn {chunk, position} -> Map.put(chunk, :position, position) end)
  end

  defp chunk_section(%{section: section, text: text}, opts) do
    target_tokens = Keyword.get(opts, :target_tokens, @target_tokens)
    words_per_chunk = max(round(target_tokens / @tokens_per_word), 1)
    overlap_words = round(words_per_chunk * @overlap_ratio)

    text
    |> String.split()
    |> chunk_words(words_per_chunk, overlap_words)
    |> Enum.map(fn words ->
      chunk_text = Enum.join(words, " ")

      %{
        text: chunk_text,
        token_count: estimate_tokens(chunk_text),
        metadata: section_metadata(section)
      }
    end)
  end

  defp chunk_words([], _size, _overlap), do: []
  defp chunk_words(words, size, _overlap) when length(words) <= size, do: [words]

  defp chunk_words(words, size, overlap) do
    step = max(size - overlap, 1)
    tuple = List.to_tuple(words)
    len = tuple_size(tuple)

    chunk_tuple(tuple, len, 0, size, step, [])
  end

  # Index into a tuple instead of repeated `Enum.slice/3` on the full list
  # (which is O(n²) as the start offset grows).
  defp chunk_tuple(_tuple, len, start, _size, _step, acc) when start >= len,
    do: Enum.reverse(acc)

  defp chunk_tuple(tuple, len, start, size, step, acc) do
    take = min(size, len - start)
    chunk = for i <- start..(start + take - 1), do: elem(tuple, i)
    chunk_tuple(tuple, len, start + step, size, step, [chunk | acc])
  end

  defp section_metadata(nil), do: %{}
  defp section_metadata(section), do: %{"section" => Atom.to_string(section)}

  @doc "Rough token estimate (~1.3 tokens per word) — see moduledoc."
  def estimate_tokens(text) do
    text |> String.split() |> length() |> Kernel.*(@tokens_per_word) |> round()
  end
end
