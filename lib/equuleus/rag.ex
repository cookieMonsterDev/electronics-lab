defmodule Equuleus.RAG do
  @moduledoc """
  The local knowledge base: chunking + embedding filings/materials into
  `chunks`/`chunk_embeddings`, and vector search over them.

  This is the `ChunkAndEmbed` half of the ingestion pipeline in
  `docs/build-plan.md` §4.2 — `Equuleus.Workers.CompanySync` handles the
  structured-data half (profile, filings list, financial_facts); this
  module turns each filing's HTML into embedded, retrievable text.
  """

  import Ecto.Query, warn: false

  alias Equuleus.LLM
  alias Equuleus.RAG.Chunk
  alias Equuleus.RAG.Chunker
  alias Equuleus.RAG.Document
  alias Equuleus.RAG.FilingExtractor
  alias Equuleus.Repo

  # SQLite caps bound variables per statement at 32766 (see the same guard
  # in Equuleus.Financials/Equuleus.Companies); a single filing can produce
  # thousands of chunks, so batch the bulk insert.
  @insert_batch_size 500
  # Keeps a single embedding request payload reasonably sized.
  @embed_batch_size 32

  @doc """
  Ingests one filing's raw HTML: dedupes by content hash, splits it into
  sections, chunks, embeds, and stores the result. Returns
  `{:ok, {document, :inserted | :unchanged}}` — `:unchanged` when a
  document with the same `content_hash` already exists (the filing's HTML
  hasn't changed since the last ingest, so re-embedding is skipped).
  """
  def ingest_filing(filing, html, opts \\ []) do
    ingest(html, opts, fn -> FilingExtractor.extract_sections(html) end, fn content_hash,
                                                                            chunks ->
      filing_document_attrs(filing, content_hash, chunks)
    end)
  end

  @doc """
  Ingests one material's extracted plain text (a book/article/note/URL —
  see `Equuleus.Materials`): same dedupe/chunk/embed/store flow as
  `ingest_filing/3`, but over a single whole-document section instead of a
  filing's named sections.
  """
  def ingest_material(material, text, opts \\ []) do
    ingest(text, opts, fn -> [%{section: nil, text: text}] end, fn content_hash, chunks ->
      material_document_attrs(material, content_hash, chunks)
    end)
  end

  @doc """
  Ingests one chat attachment's extracted plain text, scoped to the message
  it was attached to (`source_id`) so multiple attachments on the same
  message don't collide — same dedupe/chunk/embed/store flow as
  `ingest_filing/3` and `ingest_material/3`.
  """
  def ingest_chat_upload(message, filename, text, opts \\ []) do
    ingest(text, opts, fn -> [%{section: nil, text: text}] end, fn content_hash, chunks ->
      chat_upload_document_attrs(message, filename, content_hash, chunks)
    end)
  end

  defp ingest(content, opts, sections_fn, attrs_fn) do
    content_hash = hash(content)

    case Repo.get_by(Document, content_hash: content_hash) do
      %Document{} = document -> {:ok, {document, :unchanged}}
      nil -> insert_document(content_hash, sections_fn, attrs_fn, opts)
    end
  end

  defp insert_document(content_hash, sections_fn, attrs_fn, opts) do
    chunks = sections_fn.() |> Chunker.chunk_sections(opts)

    with {:ok, embeddings} <- embed_chunks(chunks, opts) do
      Repo.transaction(fn ->
        attrs = attrs_fn.(content_hash, chunks)

        case %Document{} |> Document.changeset(attrs) |> Repo.insert() do
          {:ok, document} ->
            chunk_ids = insert_chunks(document.id, chunks)
            insert_embeddings(chunk_ids, embeddings)
            {document, :inserted}

          {:error, changeset} ->
            Repo.rollback(changeset)
        end
      end)
    end
  end

  defp filing_document_attrs(filing, content_hash, chunks) do
    %{
      source_type: :filing,
      source_id: filing.id,
      company_id: filing.company_id,
      title: "#{filing.form} — #{filing.report_date || filing.filing_date}",
      url: filing.primary_doc_url,
      content_hash: content_hash,
      token_count: Enum.sum(Enum.map(chunks, & &1.token_count))
    }
  end

  defp material_document_attrs(material, content_hash, chunks) do
    %{
      source_type: :material,
      source_id: material.id,
      title: material.title,
      url: material.source_url,
      content_hash: content_hash,
      token_count: Enum.sum(Enum.map(chunks, & &1.token_count))
    }
  end

  defp chat_upload_document_attrs(message, filename, content_hash, chunks) do
    %{
      source_type: :chat_upload,
      source_id: message.id,
      title: filename,
      content_hash: content_hash,
      token_count: Enum.sum(Enum.map(chunks, & &1.token_count))
    }
  end

  defp embed_chunks([], _opts), do: {:ok, []}

  defp embed_chunks(chunks, opts) do
    chunks
    |> Enum.map(& &1.text)
    |> Enum.chunk_every(@embed_batch_size)
    |> Enum.reduce_while({:ok, []}, fn batch, {:ok, acc} ->
      case LLM.embed(batch, opts) do
        {:ok, vectors} -> {:cont, {:ok, acc ++ vectors}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp insert_chunks(document_id, chunks) do
    now = NaiveDateTime.truncate(NaiveDateTime.utc_now(), :second)

    rows =
      Enum.map(chunks, fn chunk ->
        %{
          document_id: document_id,
          position: chunk.position,
          text: chunk.text,
          token_count: chunk.token_count,
          metadata: chunk.metadata,
          inserted_at: now,
          updated_at: now
        }
      end)

    rows
    |> Enum.chunk_every(@insert_batch_size)
    |> Enum.each(fn batch ->
      Repo.insert_all(Chunk, batch,
        on_conflict: :nothing,
        conflict_target: [:document_id, :position]
      )
    end)

    Chunk
    |> where([c], c.document_id == ^document_id)
    |> order_by([c], asc: c.position)
    |> select([c], c.id)
    |> Repo.all()
  end

  defp insert_embeddings(chunk_ids, embeddings) do
    Enum.zip(chunk_ids, embeddings)
    |> Enum.each(fn {chunk_id, vector} ->
      Ecto.Adapters.SQL.query!(
        Repo,
        "INSERT INTO chunk_embeddings (chunk_id, embedding) VALUES (?1, ?2)",
        [chunk_id, Jason.encode!(vector)]
      )
    end)
  end

  defp hash(text), do: :crypto.hash(:sha256, text) |> Base.encode16(case: :lower)

  @doc """
  Filing ids among `filing_ids` that already have an ingested document —
  used to skip re-fetching/re-embedding filings already in the knowledge
  base.
  """
  def ingested_filing_ids(filing_ids) do
    Document
    |> where([d], d.source_type == :filing and d.source_id in ^filing_ids)
    |> select([d], d.source_id)
    |> Repo.all()
    |> MapSet.new()
  end

  @doc "Count of filing documents ingested into the knowledge base for a company."
  def filing_document_count(company_id) do
    Document
    |> where([d], d.source_type == :filing and d.company_id == ^company_id)
    |> Repo.aggregate(:count)
  end

  @doc """
  The ingested document for a material, with its chunks preloaded (nil if
  the material hasn't been ingested yet, e.g. still `:pending` or `:error`).
  """
  def material_document(material_id) do
    case Repo.get_by(Document, source_type: :material, source_id: material_id) do
      nil -> nil
      document -> Repo.preload(document, :chunks)
    end
  end

  @doc """
  Fetches a filing's full section text — every chunk tagged with `section`
  (see `Equuleus.RAG.FilingExtractor`'s `:business`/`:risk_factors`/`:mdna`/
  `:financial_statements` atoms), concatenated in position order. Bigger
  context than a single `search/2` chunk result, for the agent's
  `get_filing_section` tool. Returns `{:error, :not_ingested}` if the filing
  has no document yet, or `{:error, :section_not_found}` if it does but
  never matched that section (e.g. irregular filing formatting).
  """
  def filing_section(filing_id, section) do
    case Repo.get_by(Document, source_type: :filing, source_id: filing_id) do
      nil ->
        {:error, :not_ingested}

      document ->
        text =
          Chunk
          |> where([c], c.document_id == ^document.id)
          |> order_by([c], asc: c.position)
          |> Repo.all()
          |> Enum.filter(&(&1.metadata["section"] == Atom.to_string(section)))
          |> Enum.map_join(" ", & &1.text)

        if text == "", do: {:error, :section_not_found}, else: {:ok, text}
    end
  end

  @doc """
  Deletes the ingested document (and its chunks/embeddings) for a given
  `source_type`/`source_id`, if one exists — used before deleting a
  material outright, since `documents.source_id` isn't a real foreign key
  and so isn't cleaned up by cascade.
  """
  def delete_source_document(source_type, source_id) do
    case Repo.get_by(Document, source_type: source_type, source_id: source_id) do
      nil -> :ok
      document -> delete_document(document)
    end
  end

  defp delete_document(document) do
    chunk_ids =
      Chunk |> where([c], c.document_id == ^document.id) |> select([c], c.id) |> Repo.all()

    Repo.transaction(fn ->
      Repo.delete!(document)

      Enum.each(chunk_ids, fn chunk_id ->
        Ecto.Adapters.SQL.query!(Repo, "DELETE FROM chunk_embeddings WHERE chunk_id = ?1", [
          chunk_id
        ])
      end)
    end)

    :ok
  end

  @doc """
  Vector search over the knowledge base: embeds `query_text`, runs a KNN
  lookup against `chunk_embeddings`, then loads the matching chunks (with
  their parent document) in nearest-first order. Options:

    * `:limit` — max results (default 8)
    * `:k` — candidate pool size before filtering (default `limit * 3`)
    * `:company_id` — restrict to one company's documents
    * `:source_type` — restrict to `:filing` | `:material` | `:chat_upload`
    * `:keyword` — additionally require this substring in the chunk text
  """
  def search(query_text, opts \\ []) do
    limit = Keyword.get(opts, :limit, 8)
    k = Keyword.get(opts, :k, limit * 3)

    with {:ok, [query_embedding]} <- LLM.embed([query_text], opts) do
      chunk_ids = knn_chunk_ids(query_embedding, k)
      {:ok, load_ranked_chunks(chunk_ids, limit, opts)}
    end
  end

  defp knn_chunk_ids(_query_embedding, k) when k <= 0, do: []

  defp knn_chunk_ids(query_embedding, k) do
    {:ok, %{rows: rows}} =
      Ecto.Adapters.SQL.query(
        Repo,
        "SELECT chunk_id FROM chunk_embeddings WHERE embedding MATCH ?1 AND k = ?2 ORDER BY distance",
        [Jason.encode!(query_embedding), k]
      )

    Enum.map(rows, fn [chunk_id] -> chunk_id end)
  end

  defp load_ranked_chunks([], _limit, _opts), do: []

  defp load_ranked_chunks(chunk_ids, limit, opts) do
    chunks_by_id =
      Chunk
      |> where([c], c.id in ^chunk_ids)
      |> join(:inner, [c], d in Document, on: d.id == c.document_id)
      |> filter_company(opts[:company_id])
      |> filter_source_type(opts[:source_type])
      |> filter_keyword(opts[:keyword])
      |> select([c, d], {c.id, %{chunk: c, document: d}})
      |> Repo.all()
      |> Map.new()

    chunk_ids
    |> Enum.map(&Map.get(chunks_by_id, &1))
    |> Enum.reject(&is_nil/1)
    |> Enum.take(limit)
  end

  defp filter_company(query, nil), do: query
  defp filter_company(query, company_id), do: where(query, [c, d], d.company_id == ^company_id)

  defp filter_source_type(query, nil), do: query

  defp filter_source_type(query, source_type),
    do: where(query, [c, d], d.source_type == ^source_type)

  defp filter_keyword(query, nil), do: query

  defp filter_keyword(query, keyword),
    do: where(query, [c, d], like(c.text, ^"%#{keyword}%"))
end
