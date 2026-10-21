defmodule Equuleus.RAGTest do
  # SQLite's Sandbox mode doesn't isolate concurrent transactions the way
  # Postgres does (see Equuleus.DataCase's moduledoc), so this runs serialized.
  use Equuleus.DataCase, async: false

  alias Equuleus.Chat
  alias Equuleus.Companies
  alias Equuleus.Config
  alias Equuleus.Materials
  alias Equuleus.RAG
  alias Equuleus.RAG.Chunk
  alias Equuleus.RAG.Document
  alias Equuleus.Settings
  alias Equuleus.Workers.EmbedChunk

  setup do
    {:ok, company} =
      Companies.create_company(%{cik: "1045810", name: "NVIDIA Corp", ticker: "NVDA"})

    {:ok, company} =
      Companies.sync_profile(company, %{
        "filings" => %{
          "recent" => %{
            "accessionNumber" => ["0001045810-26-000021"],
            "form" => ["10-K"],
            "filingDate" => ["2026-02-25"],
            "reportDate" => ["2026-01-25"],
            "primaryDocument" => ["nvda-20260125.htm"],
            "size" => [1000],
            "isXBRL" => [1]
          }
        }
      })

    [filing] = Companies.list_filings(company.id)

    stub_ollama_embeddings(768, 0.5)

    %{company: company, filing: filing}
  end

  defp put_committed_embedding(dimension) do
    Settings.put(Config.settings_key(RAG, :committed_embedding), %{
      "provider" => "ollama",
      "model" => "nomic-embed-text",
      "dimension" => dimension
    })
  end

  describe "probe_embedding_dimension/2" do
    test "measures the actual vector length the backend returns, not a hardcoded model table" do
      stub_ollama_embeddings(5)
      assert {:ok, 5} = RAG.probe_embedding_dimension("ollama")
    end

    test "accepts a bare backend module directly, e.g. for a test double" do
      stub_ollama_embeddings(5)
      assert {:ok, 5} = RAG.probe_embedding_dimension(Equuleus.LLM.Backend.Ollama)
    end

    test "returns an error tuple for an unregistered backend name instead of raising" do
      assert {:error, :unknown_backend} = RAG.probe_embedding_dimension("made-up")
    end

    test "propagates a backend HTTP error instead of crashing" do
      Req.Test.stub(Equuleus.LLM.Backend.Ollama, fn conn ->
        conn |> Plug.Conn.put_status(500) |> Req.Test.json(%{"error" => "boom"})
      end)

      assert {:error, {:http_error, 500, _body}} = RAG.probe_embedding_dimension("ollama")
    end
  end

  describe "committed_embedding/0 and put_committed_embedding/3" do
    test "round-trips provider/model/dimension through Equuleus.Settings" do
      assert :ok = RAG.put_committed_embedding("openai", "text-embedding-3-small", 1536)

      assert RAG.committed_embedding() == %{
               "provider" => "openai",
               "model" => "text-embedding-3-small",
               "dimension" => 1536
             }

      assert RAG.committed_embedding_dimension() == 1536
    end

    test "committed_embedding_dimension/0 is nil when nothing has been committed" do
      Settings.put(Config.settings_key(RAG, :committed_embedding), nil)

      assert RAG.committed_embedding() == nil
      assert RAG.committed_embedding_dimension() == nil
    end
  end

  describe "compare_embedding_dimension/1" do
    test "is :ok when nothing has been committed yet — nothing to lose" do
      Settings.put(Config.settings_key(RAG, :committed_embedding), nil)

      assert RAG.compare_embedding_dimension(1536) == :ok
    end

    test "is :ok when the new dimension matches the committed one" do
      put_committed_embedding(768)

      assert RAG.compare_embedding_dimension(768) == :ok
    end

    test "is :ok when dimensions differ but there are no existing chunks to lose" do
      put_committed_embedding(768)

      assert RAG.chunk_count() == 0
      assert RAG.compare_embedding_dimension(1536) == :ok
    end

    test "requires confirmation when dimensions differ and chunks would be orphaned", %{
      filing: filing
    } do
      html = "<html><body><p>NVIDIA designs GPUs for gaming and AI.</p></body></html>"
      {:ok, {_document, :inserted}} = RAG.ingest_filing(filing, html)

      assert RAG.committed_embedding_dimension() == 768
      chunk_count = RAG.chunk_count()
      assert chunk_count > 0

      assert RAG.compare_embedding_dimension(1536) ==
               {:needs_reembed,
                %{old_dimension: 768, new_dimension: 1536, chunk_count: chunk_count}}
    end

    # Regression: only the dimension was compared, so switching to another
    # model with the same width silently mixed incompatible vector spaces.
    test "requires confirmation when the provider or model changes at the same dimension", %{
      filing: filing
    } do
      html = "<html><body><p>NVIDIA designs GPUs for gaming and AI.</p></body></html>"
      {:ok, {_document, :inserted}} = RAG.ingest_filing(filing, html)
      %{"provider" => provider, "model" => model} = RAG.committed_embedding()
      chunk_count = RAG.chunk_count()

      assert RAG.compare_embedding_dimension(768, provider, model) == :ok

      for {other_provider, other_model} <- [{provider, "other-model"}, {"gemini", model}] do
        assert RAG.compare_embedding_dimension(768, other_provider, other_model) ==
                 {:needs_reembed,
                  %{old_dimension: 768, new_dimension: 768, chunk_count: chunk_count}}
      end
    end
  end

  describe "insert_embeddings/2" do
    test "commits the dimension on the first embedding this database has ever stored" do
      Settings.put(Config.settings_key(RAG, :committed_embedding), nil)

      assert :ok = RAG.insert_embeddings([9001], [List.duplicate(0.1, 768)])
      assert RAG.committed_embedding_dimension() == 768
      assert %{"provider" => "ollama"} = RAG.committed_embedding()
    end

    test "rejects a mismatched vector instead of inserting it" do
      put_committed_embedding(768)

      assert {:error, {:dimension_mismatch, 768, 3}} =
               RAG.insert_embeddings([9002], [[0.1, 0.2, 0.3]])

      assert {:ok, %{rows: []}} =
               Ecto.Adapters.SQL.query(
                 Repo,
                 "SELECT chunk_id FROM chunk_embeddings WHERE chunk_id = ?1",
                 [9002]
               )
    end

    test "a chunk-mismatched dimension inside a real ingest rolls back the whole insert", %{
      filing: filing
    } do
      put_committed_embedding(1536)

      html = "<html><body><p>NVIDIA designs GPUs for gaming and AI.</p></body></html>"

      assert {:error, {:dimension_mismatch, 1536, 768}} = RAG.ingest_filing(filing, html)
      assert Repo.aggregate(Document, :count) == 0
    end

    test "inserts more rows than fit in a single batched statement" do
      put_committed_embedding(768)

      # Comfortably over the 500-row batch size (see @embed_insert_batch_size
      # in Equuleus.RAG) so this exercises at least two batched INSERTs.
      count = 1200
      chunk_ids = Enum.map(1..count, &(90_000 + &1))
      embeddings = List.duplicate(List.duplicate(0.2, 768), count)

      assert :ok = RAG.insert_embeddings(chunk_ids, embeddings)

      assert {:ok, %{rows: [[^count]]}} =
               Ecto.Adapters.SQL.query(
                 Repo,
                 "SELECT count(*) FROM chunk_embeddings WHERE chunk_id >= 90001 AND chunk_id <= 90000 + ?1",
                 [count]
               )
    end
  end

  describe "switch_embedding_dimension/3" do
    test "recreates chunk_embeddings at the new width and re-enqueues every existing chunk" do
      {:ok, material_one} = Materials.create_material(%{kind: :note, title: "Note one"})
      {:ok, {document_one, :inserted}} = RAG.ingest_material(material_one, "First note text.")

      {:ok, material_two} = Materials.create_material(%{kind: :note, title: "Note two"})
      {:ok, {document_two, :inserted}} = RAG.ingest_material(material_two, "Second note text.")

      [chunk_one] = Repo.preload(document_one, :chunks).chunks
      [chunk_two] = Repo.preload(document_two, :chunks).chunks

      assert RAG.committed_embedding_dimension() == 768

      assert {:ok, %{rows: old_rows}} =
               Ecto.Adapters.SQL.query(Repo, "SELECT chunk_id FROM chunk_embeddings", [])

      assert length(old_rows) == 2

      assert :ok = RAG.switch_embedding_dimension("openai", "text-embedding-3-small", 1536)

      # Recreating the vec0 table at a new width drops every existing row.
      assert {:ok, %{rows: []}} =
               Ecto.Adapters.SQL.query(Repo, "SELECT chunk_id FROM chunk_embeddings", [])

      # A vector at the new width can now be inserted without a
      # dimension-mismatch rejection — proof the table itself was resized,
      # not just the committed-dimension bookkeeping.
      assert :ok = RAG.insert_embeddings([9003], [List.duplicate(0.1, 1536)])

      assert RAG.committed_embedding() == %{
               "provider" => "openai",
               "model" => "text-embedding-3-small",
               "dimension" => 1536
             }

      assert [%{args: %{"chunk_ids" => enqueued_chunk_ids}}] = all_enqueued(worker: EmbedChunk)
      assert Enum.sort(enqueued_chunk_ids) == Enum.sort([chunk_one.id, chunk_two.id])
    end

    test "is a no-op recreation when the dimension doesn't actually change" do
      put_committed_embedding(768)

      assert :ok = RAG.insert_embeddings([9004], [List.duplicate(0.1, 768)])

      assert :ok = RAG.switch_embedding_dimension("ollama", "nomic-embed-text", 768)

      # If the table had been dropped and recreated, this row would be gone.
      assert {:ok, %{rows: [[9004]]}} =
               Ecto.Adapters.SQL.query(
                 Repo,
                 "SELECT chunk_id FROM chunk_embeddings WHERE chunk_id = ?1",
                 [9004]
               )

      refute_enqueued(worker: EmbedChunk)
    end

    test "re-enqueues every chunk, keeping the table, when only the model changes" do
      {:ok, material} = Materials.create_material(%{kind: :note, title: "Note"})
      {:ok, {document, :inserted}} = RAG.ingest_material(material, "Note text.")
      [chunk] = Repo.preload(document, :chunks).chunks
      %{"provider" => provider} = RAG.committed_embedding()

      assert :ok = RAG.switch_embedding_dimension(provider, "another-embed-model", 768)

      # Same width: the table is kept (the old vector stays until replaced).
      assert {:ok, %{rows: [[_chunk_id]]}} =
               Ecto.Adapters.SQL.query(Repo, "SELECT chunk_id FROM chunk_embeddings", [])

      assert [%{args: %{"chunk_ids" => [chunk_id]}}] = all_enqueued(worker: EmbedChunk)
      assert chunk_id == chunk.id
      assert RAG.committed_embedding()["model"] == "another-embed-model"
    end
  end

  describe "chunk_count/0" do
    test "counts chunks across every document, not scoped to one company", %{filing: filing} do
      assert RAG.chunk_count() == 0

      {:ok, _} = RAG.ingest_filing(filing, "<html><body><p>Some filing text.</p></body></html>")

      assert RAG.chunk_count() == 1
    end
  end

  describe "reembed_chunks/1 for a single chunk" do
    test "is a no-op success for a chunk id that no longer exists" do
      assert :ok = RAG.reembed_chunks([-1])
    end

    test "re-embeds and idempotently replaces an existing chunk's stored vector", %{
      filing: filing
    } do
      {:ok, {document, :inserted}} =
        RAG.ingest_filing(filing, "<html><body><p>Some filing text.</p></body></html>")

      [chunk] = Repo.preload(document, :chunks).chunks

      stub_ollama_embeddings(768, 0.9)

      assert :ok = RAG.reembed_chunks([chunk.id])
      assert :ok = RAG.reembed_chunks([chunk.id])

      assert {:ok, %{rows: rows}} =
               Ecto.Adapters.SQL.query(
                 Repo,
                 "SELECT chunk_id FROM chunk_embeddings WHERE chunk_id = ?1",
                 [chunk.id]
               )

      assert length(rows) == 1
    end

    test "propagates an empty embedding response as an error instead of crashing", %{
      filing: filing
    } do
      {:ok, {document, :inserted}} =
        RAG.ingest_filing(filing, "<html><body><p>Some filing text.</p></body></html>")

      [chunk] = Repo.preload(document, :chunks).chunks

      Req.Test.stub(Equuleus.LLM.Backend.Ollama, &Req.Test.json(&1, %{"embeddings" => []}))

      assert {:error, :empty_embedding_response} = RAG.reembed_chunks([chunk.id])
    end
  end

  describe "reembed_chunks/1" do
    test "re-embeds a batch of chunks in a single embed call" do
      {:ok, material_one} = Materials.create_material(%{kind: :note, title: "Note one"})
      {:ok, {document_one, :inserted}} = RAG.ingest_material(material_one, "First note text.")

      {:ok, material_two} = Materials.create_material(%{kind: :note, title: "Note two"})
      {:ok, {document_two, :inserted}} = RAG.ingest_material(material_two, "Second note text.")

      [chunk_one] = Repo.preload(document_one, :chunks).chunks
      [chunk_two] = Repo.preload(document_two, :chunks).chunks

      test_pid = self()

      Req.Test.stub(Equuleus.LLM.Backend.Ollama, fn conn ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        %{"input" => input} = Jason.decode!(body)
        send(test_pid, {:embed_call, length(input)})

        Req.Test.json(conn, %{
          "embeddings" => List.duplicate(List.duplicate(0.7, 768), length(input))
        })
      end)

      assert :ok = RAG.reembed_chunks([chunk_one.id, chunk_two.id])

      # One request covering both chunks, not one request per chunk.
      assert_received {:embed_call, 2}
      refute_received {:embed_call, 1}

      assert {:ok, %{rows: rows}} =
               Ecto.Adapters.SQL.query(Repo, "SELECT chunk_id FROM chunk_embeddings", [])

      assert length(rows) == 2
    end

    test "skips chunk ids that no longer exist instead of failing the whole batch", %{
      filing: filing
    } do
      {:ok, {document, :inserted}} =
        RAG.ingest_filing(filing, "<html><body><p>Some filing text.</p></body></html>")

      [chunk] = Repo.preload(document, :chunks).chunks

      assert :ok = RAG.reembed_chunks([chunk.id, -1, -2])

      assert {:ok, %{rows: [[chunk_id]]}} =
               Ecto.Adapters.SQL.query(
                 Repo,
                 "SELECT chunk_id FROM chunk_embeddings WHERE chunk_id = ?1",
                 [chunk.id]
               )

      assert chunk_id == chunk.id
    end

    test "is a no-op success when none of the chunk ids exist" do
      assert :ok = RAG.reembed_chunks([-1, -2])
    end
  end

  test "ingest_filing/2 stores a document, chunks, and embeddings", %{filing: filing} do
    html = "<html><body><p>NVIDIA designs GPUs for gaming and AI.</p></body></html>"

    assert {:ok, {document, :inserted}} = RAG.ingest_filing(filing, html)
    assert document.source_type == :filing
    assert document.source_id == filing.id
    assert document.company_id == filing.company_id

    chunks = Repo.all(from(c in Chunk, where: c.document_id == ^document.id))
    assert length(chunks) == 1
    [chunk] = chunks
    assert chunk.text =~ "NVIDIA designs GPUs"

    assert {:ok, %{rows: [[chunk_id]]}} =
             Ecto.Adapters.SQL.query(
               Repo,
               "SELECT chunk_id FROM chunk_embeddings WHERE chunk_id = ?1",
               [chunk.id]
             )

    assert chunk_id == chunk.id
  end

  test "ingest_filing/2 skips re-embedding unchanged content", %{filing: filing} do
    html = "<html><body><p>NVIDIA designs GPUs for gaming and AI.</p></body></html>"

    assert {:ok, {document, :inserted}} = RAG.ingest_filing(filing, html)
    assert {:ok, {^document, :unchanged}} = RAG.ingest_filing(filing, html)

    assert Repo.aggregate(Document, :count) == 1
  end

  test "ingested_filing_ids/1 reports which filing ids already have a document", %{
    filing: filing
  } do
    assert RAG.ingested_filing_ids([filing.id]) == MapSet.new()

    {:ok, _} = RAG.ingest_filing(filing, "<html><body><p>Some filing text.</p></body></html>")

    assert RAG.ingested_filing_ids([filing.id, -1]) == MapSet.new([filing.id])
  end

  test "filing_document_count/1 counts ingested filing documents for a company", %{
    company: company,
    filing: filing
  } do
    assert RAG.filing_document_count(company.id) == 0

    {:ok, _} = RAG.ingest_filing(filing, "<html><body><p>Some filing text.</p></body></html>")

    assert RAG.filing_document_count(company.id) == 1
  end

  test "search/2 returns the nearest chunk together with its parent document", %{
    company: company,
    filing: filing
  } do
    html = "<html><body><p>NVIDIA designs GPUs for gaming and AI.</p></body></html>"
    {:ok, {document, :inserted}} = RAG.ingest_filing(filing, html)

    assert {:ok, [%{chunk: chunk, document: found_document}]} =
             RAG.search("GPUs", company_id: company.id)

    assert found_document.id == document.id
    assert chunk.text =~ "NVIDIA designs GPUs"
  end

  test "search/2 propagates an empty embedding response as an error instead of crashing" do
    Req.Test.stub(Equuleus.LLM.Backend.Ollama, &Req.Test.json(&1, %{"embeddings" => []}))

    assert {:error, :empty_embedding_response} = RAG.search("GPUs")
  end

  test "search/2 filters out results from other companies", %{filing: filing} do
    html = "<html><body><p>NVIDIA designs GPUs for gaming and AI.</p></body></html>"
    {:ok, _} = RAG.ingest_filing(filing, html)

    {:ok, other_company} =
      Companies.create_company(%{cik: "0000320193", name: "Apple Inc.", ticker: "AAPL"})

    assert {:ok, []} = RAG.search("GPUs", company_id: other_company.id)
  end

  test "search/2 retries with a wider KNN pool when company filters under-fill", %{
    company: company,
    filing: filing
  } do
    html = "<html><body><p>NVIDIA designs GPUs for gaming and AI.</p></body></html>"
    {:ok, _} = RAG.ingest_filing(filing, html)

    # Only one matching chunk exists, so limit: 3 under-fills after the first
    # KNN pass and should trigger the adaptive widen path.
    assert {:ok, results} = RAG.search("GPUs", company_id: company.id, limit: 3)
    assert length(results) == 1
  end

  test "ingest_material/2 stores a material document with no company scope" do
    {:ok, material} =
      Materials.create_material(%{kind: :book, title: "The Intelligent Investor"})

    assert {:ok, {document, :inserted}} =
             RAG.ingest_material(
               material,
               "Margin of safety is the central concept of investing."
             )

    assert document.source_type == :material
    assert document.source_id == material.id
    assert document.company_id == nil
    assert document.title == "The Intelligent Investor"

    assert {:ok, [%{chunk: chunk}]} = RAG.search("margin of safety", source_type: :material)
    assert chunk.text =~ "Margin of safety"
  end

  test "ingest_material/2 skips re-embedding unchanged content" do
    {:ok, material} = Materials.create_material(%{kind: :note, title: "A note"})

    assert {:ok, {document, :inserted}} = RAG.ingest_material(material, "Same text.")
    assert {:ok, {^document, :unchanged}} = RAG.ingest_material(material, "Same text.")
  end

  test "material_document/1 returns the ingested document with chunks preloaded, or nil" do
    {:ok, material} = Materials.create_material(%{kind: :note, title: "A note"})

    assert RAG.material_document(material.id) == nil

    {:ok, _} = RAG.ingest_material(material, "Some material text goes here.")

    document = RAG.material_document(material.id)
    assert document.source_id == material.id
    assert length(document.chunks) == 1
  end

  test "delete_source_document/2 removes the document, its chunks, and its embeddings" do
    {:ok, material} = Materials.create_material(%{kind: :note, title: "A note"})
    {:ok, {document, :inserted}} = RAG.ingest_material(material, "Some material text.")
    [chunk] = Repo.all(from(c in Chunk, where: c.document_id == ^document.id))

    assert :ok = RAG.delete_source_document(:material, material.id)

    assert RAG.material_document(material.id) == nil
    refute Repo.get(Document, document.id)
    refute Repo.get(Chunk, chunk.id)

    assert {:ok, %{rows: []}} =
             Ecto.Adapters.SQL.query(
               Repo,
               "SELECT chunk_id FROM chunk_embeddings WHERE chunk_id = ?1",
               [chunk.id]
             )
  end

  test "delete_source_document/2 is a no-op when there's nothing to delete" do
    assert :ok = RAG.delete_source_document(:material, -1)
  end

  test "delete_source_document/2 removes more embeddings than fit in a single batched DELETE" do
    {:ok, material} = Materials.create_material(%{kind: :note, title: "A note"})

    # Comfortably over the 500-row batch size (see @embed_insert_batch_size
    # in Equuleus.RAG) so this exercises at least two batched DELETEs.
    count = 1200

    {:ok, document} =
      %Document{}
      |> Document.changeset(%{
        source_type: :material,
        source_id: material.id,
        title: "A note",
        content_hash: "batched-delete-hash",
        token_count: 0
      })
      |> Repo.insert()

    now = NaiveDateTime.truncate(NaiveDateTime.utc_now(), :second)

    chunk_rows =
      Enum.map(1..count, fn i ->
        %{
          document_id: document.id,
          position: i,
          text: "chunk #{i}",
          token_count: 1,
          metadata: %{},
          inserted_at: now,
          updated_at: now
        }
      end)

    Repo.insert_all(Chunk, chunk_rows)

    chunk_ids =
      Chunk |> where([c], c.document_id == ^document.id) |> select([c], c.id) |> Repo.all()

    embeddings = List.duplicate(List.duplicate(0.3, 768), count)
    assert :ok = RAG.insert_embeddings(chunk_ids, embeddings)

    assert :ok = RAG.delete_source_document(:material, material.id)

    placeholders =
      chunk_ids |> Enum.with_index(1) |> Enum.map_join(", ", fn {_id, i} -> "?#{i}" end)

    assert {:ok, %{rows: []}} =
             Ecto.Adapters.SQL.query(
               Repo,
               "SELECT chunk_id FROM chunk_embeddings WHERE chunk_id IN (#{placeholders})",
               chunk_ids
             )
  end

  test "ingest_chat_upload/3 stores a document scoped to the message id" do
    {:ok, conversation} = Chat.create_conversation()
    {:ok, message} = Chat.create_message(conversation.id, %{role: :user, content: "see attached"})

    assert {:ok, {document, :inserted}} =
             RAG.ingest_chat_upload(message, "notes.txt", "Attached file contents.")

    assert document.source_type == :chat_upload
    assert document.source_id == message.id
    assert document.title == "notes.txt"

    assert {:ok, [%{chunk: chunk}]} = RAG.search("attached file", source_type: :chat_upload)
    assert chunk.text =~ "Attached file contents."
  end

  test "search/2 with :conversation_id only returns chat uploads from that conversation" do
    {:ok, conversation} = Chat.create_conversation()
    {:ok, other_conversation} = Chat.create_conversation()
    {:ok, message} = Chat.create_message(conversation.id, %{role: :user, content: "mine"})

    {:ok, other_message} =
      Chat.create_message(other_conversation.id, %{role: :user, content: "theirs"})

    {:ok, material} = Materials.create_material(%{kind: :note, title: "Shared notes"})

    {:ok, _} = RAG.ingest_chat_upload(message, "mine.txt", "Attachment in this conversation.")

    {:ok, _} =
      RAG.ingest_chat_upload(other_message, "theirs.txt", "Attachment in another conversation.")

    {:ok, _} = RAG.ingest_material(material, "A material visible from every conversation.")

    assert {:ok, results} = RAG.search("attachment", conversation_id: conversation.id)

    titles = Enum.map(results, & &1.document.title) |> Enum.sort()
    assert titles == ["Shared notes", "mine.txt"]

    assert {:ok, unscoped} = RAG.search("attachment")
    assert length(unscoped) == 3
  end

  test "multiple attachments on one message stay as separate documents" do
    {:ok, conversation} = Chat.create_conversation()
    {:ok, message} = Chat.create_message(conversation.id, %{role: :user, content: "two files"})

    {:ok, {first, :inserted}} = RAG.ingest_chat_upload(message, "a.txt", "First attachment.")
    {:ok, {second, :inserted}} = RAG.ingest_chat_upload(message, "b.txt", "Second attachment.")

    assert Repo.get(Document, first.id)
    assert Repo.get(Document, second.id)
  end

  test "re-ingesting changed material content replaces the previous document" do
    {:ok, material} = Materials.create_material(%{kind: :note, title: "Evolving note"})

    {:ok, {old_document, :inserted}} = RAG.ingest_material(material, "Original text.")
    [old_chunk] = Repo.preload(old_document, :chunks).chunks

    {:ok, {new_document, :inserted}} = RAG.ingest_material(material, "Revised text.")

    assert [%Document{id: id}] =
             Repo.all(
               from(d in Document,
                 where: d.source_type == :material and d.source_id == ^material.id
               )
             )

    assert id == new_document.id
    refute Repo.get(Chunk, old_chunk.id)

    assert {:ok, %{rows: []}} =
             Ecto.Adapters.SQL.query(
               Repo,
               "SELECT chunk_id FROM chunk_embeddings WHERE chunk_id = ?1",
               [old_chunk.id]
             )

    assert RAG.material_document(material.id).id == new_document.id
    assert :ok = RAG.delete_source_document(:material, material.id)
    assert RAG.material_document(material.id) == nil
  end

  test "identical text ingested as material and chat upload stays as two documents" do
    text = "Shared notes about margin of safety."

    {:ok, material} = Materials.create_material(%{kind: :note, title: "Shared notes"})
    {:ok, conversation} = Chat.create_conversation()
    {:ok, message} = Chat.create_message(conversation.id, %{role: :user, content: "see attached"})

    assert {:ok, {material_document, :inserted}} = RAG.ingest_material(material, text)

    assert {:ok, {chat_document, :inserted}} =
             RAG.ingest_chat_upload(message, "notes.txt", text)

    assert material_document.id != chat_document.id
    assert material_document.source_type == :material
    assert material_document.source_id == material.id
    assert chat_document.source_type == :chat_upload
    assert chat_document.source_id == message.id
    assert material_document.content_hash == chat_document.content_hash
  end

  test "filing_section/2 returns a section's full text across all its chunks", %{filing: filing} do
    html = """
    <html><body>
    <p>Item 1A. Risk Factors 10</p>
    <p>Item 1A. Risk Factors</p>
    <p>Our business faces risks from competition and supply chain disruption.</p>
    </body></html>
    """

    {:ok, _} = RAG.ingest_filing(filing, html)

    assert {:ok, text} = RAG.filing_section(filing.id, :risk_factors)
    assert text =~ "competition"
  end

  test "filing_section/2 errors when the filing hasn't been ingested" do
    assert {:error, :not_ingested} = RAG.filing_section(-1, :risk_factors)
  end

  test "filing_section/2 errors when the section was never matched", %{filing: filing} do
    html = "<html><body><p>Just some notes, no recognizable sections.</p></body></html>"
    {:ok, _} = RAG.ingest_filing(filing, html)

    assert {:error, :section_not_found} = RAG.filing_section(filing.id, :risk_factors)
  end
end
