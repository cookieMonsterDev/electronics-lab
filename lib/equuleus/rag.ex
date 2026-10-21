defmodule Equuleus.RAG do
  @moduledoc """
  The local knowledge base: chunking + embedding filings/materials into
  `chunks`/`chunk_embeddings`, and vector search over them.

  This is the chunk-and-embed half of filing ingestion —
  `Equuleus.Workers.CompanySync` handles the structured-data half (profile,
  filings list, financial_facts); this module turns each filing's HTML into
  embedded, retrievable text.
  """

  import Ecto.Query, warn: false

  alias Equuleus.Chat.Message
  alias Equuleus.Config
  alias Equuleus.EctoHelpers
  alias Equuleus.LLM
  alias Equuleus.RAG.Chunk
  alias Equuleus.RAG.Chunker
  alias Equuleus.RAG.Document
  alias Equuleus.RAG.FilingExtractor
  alias Equuleus.Repo
  alias Equuleus.Settings
  alias Equuleus.Workers.EmbedChunk

  # Keeps a single embedding request payload reasonably sized.
  @embed_batch_size 32

  # Trivial input for `probe_embedding_dimension/2` — its content doesn't
  # matter, only the length of the vector the backend hands back for it.
  @probe_text "equuleus embedding dimension probe"

  # Sources that own exactly one document: re-ingesting changed content
  # replaces the previous document. A chat message can carry several
  # attachments (all with `source_id` = the message id), so `:chat_upload`
  # documents are only deduped by content hash, never replaced.
  @single_document_sources [:filing, :material]

  @doc """
  Ingests one filing's raw HTML: dedupes by `{source_type, source_id,
  content_hash}`, splits it into sections, chunks, embeds, and stores the
  result. Returns `{:ok, {document, :inserted | :unchanged}}` —
  `:unchanged` when a document for this filing with the same `content_hash`
  already exists (the filing's HTML hasn't changed since the last ingest,
  so re-embedding is skipped). When the content did change, the filing's
  previous document (chunks and embeddings included) is replaced in the
  same transaction.
  """
  def ingest_filing(filing, html, opts \\ []) do
    ingest(
      html,
      :filing,
      filing.id,
      opts,
      fn -> FilingExtractor.extract_sections(html) end,
      fn content_hash, chunks ->
        filing_document_attrs(filing, content_hash, chunks)
      end
    )
  end

  @doc """
  Ingests one material's extracted plain text (a book/article/note/URL —
  see `Equuleus.Materials`): same dedupe/chunk/embed/store flow as
  `ingest_filing/3`, but over a single whole-document section instead of a
  filing's named sections.
  """
  def ingest_material(material, text, opts \\ []) do
    ingest(
      text,
      :material,
      material.id,
      opts,
      fn -> [%{section: nil, text: text}] end,
      fn content_hash, chunks ->
        material_document_attrs(material, content_hash, chunks)
      end
    )
  end

  @doc """
  Ingests one chat attachment's extracted plain text, scoped to the message
  it was attached to (`source_id`) so multiple attachments on the same
  message don't collide — same dedupe/chunk/embed/store flow as
  `ingest_filing/3` and `ingest_material/3`.
  """
  def ingest_chat_upload(message, filename, text, opts \\ []) do
    ingest(
      text,
      :chat_upload,
      message.id,
      opts,
      fn -> [%{section: nil, text: text}] end,
      fn content_hash, chunks ->
        chat_upload_document_attrs(message, filename, content_hash, chunks)
      end
    )
  end

  defp ingest(content, source_type, source_id, opts, sections_fn, attrs_fn) do
    content_hash = hash(content)

    case Repo.get_by(Document,
           source_type: source_type,
           source_id: source_id,
           content_hash: content_hash
         ) do
      %Document{} = document -> {:ok, {document, :unchanged}}
      nil -> insert_document(source_type, source_id, content_hash, sections_fn, attrs_fn, opts)
    end
  end

  defp insert_document(source_type, source_id, content_hash, sections_fn, attrs_fn, opts) do
    chunks = sections_fn.() |> Chunker.chunk_sections(opts)

    with {:ok, embeddings} <- embed_chunks(chunks, opts) do
      # `:immediate` takes the write lock up front: the transaction reads
      # (`delete_source_document/2`) before writing, and under WAL a deferred
      # read→write upgrade fails with BUSY at once if another writer
      # committed in between, without waiting on the busy timeout.
      Repo.transaction(
        fn ->
          if source_type in @single_document_sources do
            case delete_source_document(source_type, source_id) do
              :ok -> :ok
              {:error, reason} -> Repo.rollback(reason)
            end
          end

          attrs = attrs_fn.(content_hash, chunks)

          case %Document{} |> Document.changeset(attrs) |> Repo.insert() do
            {:ok, document} ->
              chunk_ids = insert_chunks(document.id, chunks)

              case insert_embeddings(chunk_ids, embeddings) do
                :ok -> {document, :inserted}
                {:error, reason} -> Repo.rollback(reason)
              end

            {:error, changeset} ->
              Repo.rollback(changeset)
          end
        end,
        mode: :immediate
      )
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
    result =
      chunks
      |> Enum.map(& &1.text)
      |> Enum.chunk_every(@embed_batch_size)
      |> Enum.reduce_while([], fn batch, acc ->
        case LLM.embed(batch, opts) do
          # Prepend each batch's vectors (O(1)) rather than `acc ++
          # vectors` (O(n) per batch, O(n²) overall for a large filing) —
          # restored to the original order below.
          {:ok, vectors} -> {:cont, [vectors | acc]}
          {:error, reason} -> {:halt, {:error, reason}}
        end
      end)

    case result do
      {:error, _reason} = error -> error
      batches -> {:ok, batches |> Enum.reverse() |> Enum.concat()}
    end
  end

  defp insert_chunks(document_id, chunks) do
    rows =
      Enum.map(chunks, fn chunk ->
        %{
          document_id: document_id,
          position: chunk.position,
          text: chunk.text,
          token_count: chunk.token_count,
          metadata: chunk.metadata
        }
      end)

    EctoHelpers.insert_in_batches(
      rows,
      fn batch ->
        Repo.insert_all(Chunk, batch,
          on_conflict: :nothing,
          conflict_target: [:document_id, :position]
        )
      end,
      fn _result, acc -> acc end,
      :ok
    )

    Chunk
    |> where([c], c.document_id == ^document_id)
    |> order_by([c], asc: c.position)
    |> select([c], c.id)
    |> Repo.all()
  end

  @doc """
  Inserts one `chunk_embeddings` row per `{chunk_id, vector}` pair.

  The embedding-dimension invariant is enforced here, at the write
  boundary, rather than merely documented: every vector's length is
  checked against `committed_embedding_dimension/0` *before* anything is
  inserted, so a dimension-mismatched vector (e.g. from switching the
  embedding backend without going through the guarded
  `switch_embedding_dimension/3` path) is rejected with
  `{:error, {:dimension_mismatch, expected, got}}` instead of either
  silently corrupting vector search or crashing on a raw SQL error from
  the vec0 virtual table. If nothing has been committed yet (fresh
  install, or the very first embedding this database has ever stored),
  the first vector's length becomes the committed dimension, recorded
  under the currently configured embedding backend/model — see
  `put_committed_embedding/3`.
  """
  @spec insert_embeddings([integer()], [[float()]]) ::
          :ok | {:error, {:dimension_mismatch, pos_integer(), pos_integer()} | term()}
  def insert_embeddings(chunk_ids, embeddings) do
    with {:ok, expected_dimension} <- expected_dimension(embeddings),
         :ok <- check_dimensions(embeddings, expected_dimension),
         :ok <- do_insert_embeddings(chunk_ids, embeddings) do
      :ok
    end
  end

  defp expected_dimension([]), do: {:ok, nil}

  defp expected_dimension(embeddings) do
    case committed_embedding_dimension() do
      nil ->
        [first | _] = embeddings
        dimension = length(first)
        record_configured_backend_as_committed(dimension)
        {:ok, dimension}

      dimension ->
        {:ok, dimension}
    end
  end

  defp check_dimensions(_embeddings, nil), do: :ok

  defp check_dimensions(embeddings, expected_dimension) do
    case Enum.find(embeddings, &(length(&1) != expected_dimension)) do
      nil -> :ok
      mismatched -> {:error, {:dimension_mismatch, expected_dimension, length(mismatched)}}
    end
  end

  defp record_configured_backend_as_committed(dimension) do
    provider = LLM.embed_backend_name()
    {:ok, module} = LLM.backend_module(provider)
    put_committed_embedding(provider, Config.get(module, :embed_model), dimension)
  end

  # 500 rows/batch keeps a single statement's bound-var count (2 per row)
  # far under SQLite's 32766 cap while still turning a hundreds-of-chunks
  # filing into a handful of round-trips instead of one per row.
  @embed_insert_batch_size 500

  defp do_insert_embeddings(chunk_ids, embeddings) do
    chunk_ids
    |> Enum.zip(embeddings)
    |> Enum.chunk_every(@embed_insert_batch_size)
    |> Enum.reduce_while(:ok, fn batch, :ok ->
      case insert_embedding_batch(batch) do
        {:ok, _result} -> {:cont, :ok}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
  end

  defp insert_embedding_batch(pairs) do
    placeholders =
      pairs
      |> Enum.with_index()
      |> Enum.map_join(", ", fn {_pair, i} -> "(?#{i * 2 + 1}, ?#{i * 2 + 2})" end)

    params = Enum.flat_map(pairs, fn {chunk_id, vector} -> [chunk_id, Jason.encode!(vector)] end)

    Ecto.Adapters.SQL.query(
      Repo,
      "INSERT INTO chunk_embeddings (chunk_id, embedding) VALUES #{placeholders}",
      params
    )
  end

  @doc """
  Re-embeds a batch of existing chunks (by id) in one `LLM.embed/2` call
  and replaces their `chunk_embeddings` rows — used by
  `Equuleus.Workers.EmbedChunk` to rebuild vectors after
  `switch_embedding_dimension/3` drops and recreates the vec0 table at a
  new width. One embed call per batch (rather than one per chunk) cuts
  the LLM round-trips for a bulk re-embed by the batch factor. Deletes any
  existing rows for the batch first so retries are idempotent (the vec0
  table's `chunk_id` is a primary key — a bare `INSERT` would fail on a
  second attempt). Chunk ids no longer present (e.g. deleted since the
  job was enqueued) are silently skipped rather than failing the batch.
  """
  @spec reembed_chunks([integer()]) :: :ok | {:error, term()}
  def reembed_chunks(chunk_ids) do
    case Chunk |> where([c], c.id in ^chunk_ids) |> Repo.all() do
      [] ->
        :ok

      chunks ->
        texts = Enum.map(chunks, & &1.text)
        ids = Enum.map(chunks, & &1.id)

        with {:ok, vectors} <- LLM.embed(texts),
             :ok <- check_vector_count(vectors, ids) do
          replace_chunk_embeddings(ids, vectors)
        end
    end
  end

  # Delete+insert must be atomic: a failed insert after a successful delete
  # would otherwise leave the batch without vectors until the next retry.
  defp replace_chunk_embeddings(ids, vectors) do
    Repo.transaction(fn ->
      case delete_chunk_embeddings(ids) do
        {:ok, _result} ->
          case insert_embeddings(ids, vectors) do
            :ok -> :ok
            {:error, reason} -> Repo.rollback(reason)
          end

        {:error, reason} ->
          Repo.rollback(reason)
      end
    end)
    |> case do
      {:ok, :ok} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  # A well-behaved backend returns exactly one vector per input text, but
  # treating that as guaranteed would crash on a malformed/short response
  # instead of propagating it as a normal error — mirrors the explicit
  # `{:ok, []}` handling in `probe_embedding_dimension/2`.
  defp check_vector_count([], _ids), do: {:error, :empty_embedding_response}
  defp check_vector_count(vectors, ids) when length(vectors) == length(ids), do: :ok

  defp check_vector_count(vectors, _ids),
    do: {:error, {:embedding_count_mismatch, length(vectors)}}

  # A well-behaved backend returns exactly one vector for a one-text
  # `embed/2` call, but treating that as guaranteed (`{:ok, [vector]} =`)
  # would crash on the edge case of an empty response instead of
  # propagating it as a normal error — mirrors the explicit `{:ok, []}`
  # handling in `probe_embedding_dimension/2`.
  defp first_embedding([vector | _]), do: {:ok, vector}
  defp first_embedding([]), do: {:error, :empty_embedding_response}

  @doc "Total number of chunks stored across the whole knowledge base."
  @spec chunk_count() :: non_neg_integer()
  def chunk_count, do: Repo.aggregate(Chunk, :count)

  @doc """
  Determines the vector dimension of `backend`'s *currently configured*
  embed model by making one real embedding call and measuring the
  returned vector's length, rather than looking anything up in a
  hardcoded model→dimension table — embed models are free-text config
  (see each backend's `config_spec/0`), so such a table would go stale.

  `backend` is a `Equuleus.LLM.backend_names/0` string (e.g. `"openai"`)
  or, for tests that inject a backend module directly, the bare module.
  `opts` is forwarded to `Equuleus.LLM.embed/2` (e.g. `:req_options` for
  tests). Returns `{:ok, dimension} | {:error, reason}`.

  Exposed publicly so Settings and foreign-database-open validation can
  share the same probe without duplicating it.
  """
  @spec probe_embedding_dimension(String.t() | module(), keyword()) ::
          {:ok, pos_integer()} | {:error, term()}
  def probe_embedding_dimension(backend, opts \\ [])

  def probe_embedding_dimension(backend, opts) when is_binary(backend) do
    case LLM.backend_module(backend) do
      {:ok, module} -> probe_embedding_dimension(module, opts)
      {:error, :unknown_backend} = error -> error
    end
  end

  def probe_embedding_dimension(backend_module, opts) when is_atom(backend_module) do
    case LLM.embed([@probe_text], Keyword.put(opts, :backend, backend_module)) do
      {:ok, [vector | _]} -> {:ok, length(vector)}
      {:ok, []} -> {:error, :empty_embedding_response}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  The embedding backend/model/dimension the `chunk_embeddings` table is
  currently committed to — `%{"provider" => ..., "model" => ..., "dimension" => ...}`,
  or `nil` if nothing's been embedded or switched yet (a brand-new
  database, or one from before this guard existed).
  """
  @spec committed_embedding() :: map() | nil
  def committed_embedding, do: Settings.get(committed_embedding_key(), nil)

  @doc "Just the dimension from `committed_embedding/0`, or `nil`."
  @spec committed_embedding_dimension() :: pos_integer() | nil
  def committed_embedding_dimension do
    case committed_embedding() do
      %{"dimension" => dimension} -> dimension
      _ -> nil
    end
  end

  @doc """
  Records `provider`/`model`/`dimension` as the embedding config the
  `chunk_embeddings` table is committed to. Called automatically the
  first time an embedding is ever inserted (see `insert_embeddings/2`)
  and by `switch_embedding_dimension/3`; also used when validating a
  foreign database on open.
  """
  @spec put_committed_embedding(String.t(), String.t() | nil, pos_integer()) :: :ok
  def put_committed_embedding(provider, model, dimension) do
    Settings.put(committed_embedding_key(), %{
      "provider" => to_string(provider),
      "model" => model,
      "dimension" => dimension
    })
  end

  defp committed_embedding_key, do: Config.settings_key(__MODULE__, :committed_embedding)

  @doc """
  Compares `new_dimension` (from `probe_embedding_dimension/2`) — and, when
  given, the `provider`/`model` that produced it — against the committed
  embedding (`committed_embedding/0`) and reports whether switching to it
  can happen immediately or needs confirmation first:

    * `:ok` — nothing committed yet, the same embedding is already
      committed, or there are no existing chunks to lose — safe to switch
      immediately.
    * `{:needs_reembed, %{old_dimension:, new_dimension:, chunk_count:}}` —
      the dimension differs, or the provider/model differs at the same
      dimension (its vectors live in a different space, so search against
      the old ones returns garbage). Existing chunks must be re-embedded;
      the caller should confirm with the user before calling
      `switch_embedding_dimension/3`.

  Without `provider`/`model` only the dimension is compared. Shared by
  Settings and foreign-database-open validation.
  """
  @spec compare_embedding_dimension(pos_integer(), String.t() | nil, String.t() | nil) ::
          :ok
          | {:needs_reembed,
             %{
               old_dimension: pos_integer(),
               new_dimension: pos_integer(),
               chunk_count: pos_integer()
             }}
  def compare_embedding_dimension(new_dimension, provider \\ nil, model \\ nil) do
    committed = committed_embedding()

    with %{"dimension" => old_dimension} <- committed,
         true <-
           old_dimension != new_dimension or
             (not is_nil(provider) and embedding_model_changed?(committed, provider, model)),
         count when count > 0 <- chunk_count() do
      {:needs_reembed,
       %{old_dimension: old_dimension, new_dimension: new_dimension, chunk_count: count}}
    else
      _no_reembed_needed -> :ok
    end
  end

  defp embedding_model_changed?(committed, provider, model),
    do: committed["provider"] != to_string(provider) or committed["model"] != model

  @doc """
  Probes `backend`'s embedding dimension and decides whether switching is
  immediate or needs a re-embed confirmation. Returns:

    * `{:ok, :no_conflict, %{backend:, model:, dimension:}}`
    * `{:ok, :needs_reembed, %{backend:, model:, dimension:, info:}}`
    * `{:error, reason}` when the probe fails
  """
  @spec evaluate_embedding_switch(String.t()) ::
          {:ok, :no_conflict, map()}
          | {:ok, :needs_reembed, map()}
          | {:error, term()}
  def evaluate_embedding_switch(backend) when is_binary(backend) do
    with {:ok, dimension} <- probe_embedding_dimension(backend),
         {:ok, module} <- LLM.backend_module(backend) do
      model = Config.get(module, :embed_model)
      decision = %{backend: backend, model: model, dimension: dimension}

      case compare_embedding_dimension(dimension, backend, model) do
        :ok ->
          {:ok, :no_conflict, decision}

        {:needs_reembed, info} ->
          {:ok, :needs_reembed, Map.put(decision, :info, info)}
      end
    end
  end

  @doc """
  After opening another database, checks whether the active embedding
  backend conflicts with the DB's committed dimension. Used by Settings
  to offer a re-embed prompt.
  """
  @spec check_database_embedding_conflict() ::
          :ok
          | {:needs_reembed, map()}
          | {:error, term()}
  def check_database_embedding_conflict do
    if chunk_count() > 0 and not is_nil(committed_embedding()) do
      backend = LLM.embed_backend_name()

      case evaluate_embedding_switch(backend) do
        {:ok, :no_conflict, _decision} -> :ok
        {:ok, :needs_reembed, decision} -> {:needs_reembed, decision}
        {:error, _reason} = error -> error
      end
    else
      :ok
    end
  end

  @doc """
  Applies a new embedding backend/model/dimension: if `dimension` differs
  from what's currently committed, drops and recreates the
  `chunk_embeddings` vec0 table at the new width (raw DDL — the width is
  only known at runtime, unlike the migration's fixed `FLOAT[768]`) and
  re-enqueues an `Equuleus.Workers.EmbedChunk` job for every existing
  chunk (a no-op when there are none, e.g. right after a fresh install or
  when `compare_embedding_dimension/3` returned `:ok` because nothing was
  at risk). A different provider or model at the same dimension keeps the
  table but still re-enqueues every chunk, whose jobs replace the stale
  vectors in place. Always records the new committed embedding afterward.

  Safe to call directly for the no-confirmation-needed paths
  (`compare_embedding_dimension/3` returning `:ok`) as well as, after the
  user explicitly confirms, the `{:needs_reembed, _}` path — the
  recreate-table step is skipped automatically when it isn't needed.
  """
  @spec switch_embedding_dimension(String.t(), String.t() | nil, pos_integer()) ::
          :ok | {:error, term()}
  def switch_embedding_dimension(provider, model, dimension) do
    with :ok <- reconcile_chunk_embeddings(committed_embedding(), provider, model, dimension) do
      put_committed_embedding(provider, model, dimension)
      :ok
    end
  end

  defp reconcile_chunk_embeddings(
         %{"dimension" => dimension} = committed,
         provider,
         model,
         dimension
       ) do
    if embedding_model_changed?(committed, provider, model),
      do: reembed_all_chunks(),
      else: :ok
  end

  defp reconcile_chunk_embeddings(_committed, _provider, _model, dimension) do
    with :ok <- recreate_chunk_embeddings_table(dimension) do
      reembed_all_chunks()
    end
  end

  defp recreate_chunk_embeddings_table(dimension) when is_integer(dimension) and dimension > 0 do
    with {:ok, _result} <- Ecto.Adapters.SQL.query(Repo, "DROP TABLE IF EXISTS chunk_embeddings"),
         {:ok, _result} <-
           Ecto.Adapters.SQL.query(
             Repo,
             "CREATE VIRTUAL TABLE chunk_embeddings USING vec0(chunk_id INTEGER PRIMARY KEY, embedding FLOAT[#{dimension}])"
           ) do
      :ok
    end
  end

  @doc """
  Enqueues an `Equuleus.Workers.EmbedChunk` job for every chunk currently
  in the knowledge base, batched `@embed_batch_size` chunks per job (the
  same batch size inline ingest embeds with) — used by
  `switch_embedding_dimension/3` after recreating `chunk_embeddings` at a
  new width, since that drops every existing vector. A no-op (inserts
  nothing) when there are no chunks.
  """
  @spec reembed_all_chunks() :: :ok
  def reembed_all_chunks do
    case Chunk |> select([c], c.id) |> Repo.all() do
      [] ->
        :ok

      chunk_ids ->
        # Batch `Oban.insert_all/1` the same way `do_insert_embeddings/2`
        # batches raw SQL — a large KB can enqueue thousands of jobs, and a
        # single multi-row INSERT blows past SQLite's 32766 bind-var cap.
        chunk_ids
        |> Enum.chunk_every(@embed_batch_size)
        |> Enum.map(&EmbedChunk.new(%{"chunk_ids" => &1}))
        |> Enum.chunk_every(@embed_insert_batch_size)
        |> Enum.each(&Oban.insert_all/1)

        :ok
    end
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
    case latest_source_document(:material, material_id) do
      nil -> nil
      document -> Repo.preload(document, :chunks)
    end
  end

  # Databases written before re-ingest replaced the previous document can
  # still hold several documents per filing/material; the newest wins.
  defp latest_source_document(source_type, source_id) do
    source_type
    |> source_documents_query(source_id)
    |> order_by([d], desc: d.id)
    |> limit(1)
    |> Repo.one()
  end

  defp source_documents_query(source_type, source_id) do
    where(Document, [d], d.source_type == ^source_type and d.source_id == ^source_id)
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
    case latest_source_document(:filing, filing_id) do
      nil ->
        {:error, :not_ingested}

      document ->
        section_name = Atom.to_string(section)

        texts =
          Chunk
          |> where([c], c.document_id == ^document.id)
          |> where(
            [c],
            fragment("json_extract(?, '$.section') = ?", c.metadata, ^section_name)
          )
          |> order_by([c], asc: c.position)
          |> select([c], c.text)
          |> Repo.all()

        case texts do
          [] -> {:error, :section_not_found}
          texts -> {:ok, Enum.join(texts, " ")}
        end
    end
  end

  @doc """
  Deletes every ingested document (and its chunks/embeddings) for a given
  `source_type`/`source_id` — used before deleting a material outright,
  since `documents.source_id` isn't a real foreign key and so isn't cleaned
  up by cascade, and when re-ingesting changed content.
  """
  def delete_source_document(source_type, source_id) do
    source_type
    |> source_documents_query(source_id)
    |> delete_documents()
  end

  @doc """
  Deletes every `:chat_upload` document attached to a message of
  `conversation_id`, in one lookup — used before deleting the conversation,
  since `documents.source_id` isn't a real foreign key.
  """
  def delete_conversation_uploads(conversation_id) do
    Document
    |> where(
      [d],
      d.source_type == :chat_upload and
        d.source_id in subquery(conversation_message_ids(conversation_id))
    )
    |> delete_documents()
  end

  defp delete_documents(query) do
    query
    |> Repo.all()
    |> Enum.reduce_while(:ok, fn document, :ok ->
      case delete_document(document) do
        :ok -> {:cont, :ok}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
  end

  defp delete_document(document) do
    chunk_ids =
      Chunk |> where([c], c.document_id == ^document.id) |> select([c], c.id) |> Repo.all()

    Repo.transaction(fn ->
      Repo.delete!(document)

      case delete_chunk_embeddings(chunk_ids) do
        {:ok, _result} -> :ok
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
    |> case do
      {:ok, :ok} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  defp delete_chunk_embeddings(chunk_ids) do
    chunk_ids
    |> Enum.chunk_every(@embed_insert_batch_size)
    |> Enum.reduce_while({:ok, nil}, fn batch, {:ok, _} ->
      case delete_chunk_embeddings_batch(batch) do
        {:ok, _result} = ok -> {:cont, ok}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
  end

  defp delete_chunk_embeddings_batch(chunk_ids) do
    placeholders =
      chunk_ids |> Enum.with_index(1) |> Enum.map_join(", ", fn {_id, i} -> "?#{i}" end)

    Ecto.Adapters.SQL.query(
      Repo,
      "DELETE FROM chunk_embeddings WHERE chunk_id IN (#{placeholders})",
      chunk_ids
    )
  end

  @doc """
  Vector search over the knowledge base: embeds `query_text`, runs a KNN
  lookup against `chunk_embeddings`, then loads the matching chunks (with
  their parent document) in nearest-first order. Options:

    * `:limit` — max results (default 8)
    * `:k` — candidate pool size before filtering (default `limit * 3`)
    * `:company_id` — restrict to one company's documents
    * `:source_type` — restrict to `:filing` | `:material` | `:chat_upload`
    * `:conversation_id` — restrict `:chat_upload` documents to attachments
      of messages in this conversation (other source types are unaffected)

  When relational filters are set and the first pass under-fills `:limit`,
  the candidate pool is widened once (up to `min(k * 5, 500)`) so a
  scoped search across many companies still returns a full page of hits
  when enough matching vectors exist.
  """
  def search(query_text, opts \\ []) do
    limit = Keyword.get(opts, :limit, 8)
    default_k = limit * 3
    k = Keyword.get(opts, :k, default_k)
    explicit_k? = Keyword.has_key?(opts, :k)

    with {:ok, embeddings} <- LLM.embed([query_text], opts),
         {:ok, query_embedding} <- first_embedding(embeddings),
         {:ok, chunk_ids} <- knn_chunk_ids(query_embedding, k) do
      results = load_ranked_chunks(chunk_ids, limit, opts)

      if length(results) < limit and filtered_search?(opts) and not explicit_k? do
        wider_k = min(k * 5, 500)

        if wider_k > k do
          case knn_chunk_ids(query_embedding, wider_k) do
            {:ok, more_ids} -> {:ok, load_ranked_chunks(more_ids, limit, opts)}
            {:error, _reason} = error -> error
          end
        else
          {:ok, results}
        end
      else
        {:ok, results}
      end
    end
  end

  defp filtered_search?(opts),
    do: Enum.any?([:company_id, :source_type, :conversation_id], &(opts[&1] != nil))

  defp knn_chunk_ids(_query_embedding, k) when k <= 0, do: {:ok, []}

  defp knn_chunk_ids(query_embedding, k) do
    case Ecto.Adapters.SQL.query(
           Repo,
           "SELECT chunk_id FROM chunk_embeddings WHERE embedding MATCH ?1 AND k = ?2 ORDER BY distance",
           [Jason.encode!(query_embedding), k]
         ) do
      {:ok, %{rows: rows}} -> {:ok, Enum.map(rows, fn [chunk_id] -> chunk_id end)}
      {:error, _reason} = error -> error
    end
  end

  defp load_ranked_chunks([], _limit, _opts), do: []

  defp load_ranked_chunks(chunk_ids, limit, opts) do
    chunks_by_id =
      Chunk
      |> where([c], c.id in ^chunk_ids)
      |> join(:inner, [c], d in Document, on: d.id == c.document_id)
      |> filter_company(opts[:company_id])
      |> filter_source_type(opts[:source_type])
      |> filter_conversation(opts[:conversation_id])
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

  defp filter_conversation(query, nil), do: query

  defp filter_conversation(query, conversation_id) do
    where(
      query,
      [c, d],
      d.source_type != :chat_upload or
        d.source_id in subquery(conversation_message_ids(conversation_id))
    )
  end

  defp conversation_message_ids(conversation_id),
    do: from(m in Message, where: m.conversation_id == ^conversation_id, select: m.id)
end
