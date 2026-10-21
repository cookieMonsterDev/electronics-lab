defmodule Equuleus.EctoHelpers do
  @moduledoc """
  Small helpers shared by contexts that ingest external payloads (SEC
  EDGAR JSON, chunked filing text) into SQLite: parsing loosely-typed date
  strings, batching `Repo.insert_all/3` calls, and literal-substring `LIKE`
  search over user input.

  Used by `Equuleus.Companies`, `Equuleus.Financials`, `Equuleus.Materials`,
  and `Equuleus.RAG`.
  """

  @default_batch_size 500

  @doc """
  Builds a `LIKE` pattern matching `term` as a literal substring: `\\`, `%`
  and `_` in `term` are escaped with `\\`. Use with `like_escaped/2`, which
  declares that escape character.
  """
  @spec contains_pattern(String.t()) :: String.t()
  def contains_pattern(term) when is_binary(term) do
    "%" <> String.replace(term, ["\\", "%", "_"], &("\\" <> &1)) <> "%"
  end

  @doc """
  `field LIKE pattern ESCAPE '\\'` for use in queries with a pattern from
  `contains_pattern/1` (Ecto's `like/2` has no `ESCAPE` clause).
  """
  defmacro like_escaped(field, pattern) do
    quote do
      fragment("? LIKE ? ESCAPE '\\'", unquote(field), unquote(pattern))
    end
  end

  @doc """
  Parses an ISO-8601 date string (as found in SEC EDGAR JSON payloads) into
  a `Date.t()`, or `nil` on `nil` input or a malformed string.
  """
  def to_date(nil), do: nil

  def to_date(str) do
    case Date.from_iso8601(str) do
      {:ok, date} -> date
      {:error, _} -> nil
    end
  end

  @doc """
  Stamps `inserted_at`/`updated_at` on every row (same timestamp for the
  whole call) and inserts `rows` in chunks of at most `batch_size` — SQLite
  caps bound variables per statement at 32766, and a single filing/issuer
  can produce thousands of rows, so unbatched inserts risk exceeding it.

  `insert_fun.(batch)` is called for each chunk (typically
  `&Repo.insert_all(Schema, &1, ...)`); its result is folded into `acc0`
  via `reduce_fun.(batch_result, acc)`, mirroring `Enum.reduce/3`.
  """
  def insert_in_batches(rows, insert_fun, reduce_fun, acc0, batch_size \\ @default_batch_size)

  def insert_in_batches([], _insert_fun, _reduce_fun, acc0, _batch_size), do: acc0

  def insert_in_batches(rows, insert_fun, reduce_fun, acc0, batch_size) do
    now = NaiveDateTime.truncate(NaiveDateTime.utc_now(), :second)
    rows = Enum.map(rows, &Map.merge(&1, %{inserted_at: now, updated_at: now}))

    rows
    |> Enum.chunk_every(batch_size)
    |> Enum.reduce(acc0, fn batch, acc -> reduce_fun.(insert_fun.(batch), acc) end)
  end
end
