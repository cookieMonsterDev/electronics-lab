defmodule Equuleus.RAGTest do
  # SQLite's Sandbox mode doesn't isolate concurrent transactions the way
  # Postgres does (see Equuleus.DataCase's moduledoc), so this runs serialized.
  use Equuleus.DataCase, async: false

  alias Equuleus.Chat
  alias Equuleus.Companies
  alias Equuleus.Materials
  alias Equuleus.RAG
  alias Equuleus.RAG.Chunk
  alias Equuleus.RAG.Document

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

    stub_embed(fn count -> List.duplicate(List.duplicate(0.5, 768), count) end)

    %{company: company, filing: filing}
  end

  defp stub_embed(vectors_fun) do
    Req.Test.stub(Equuleus.LLM.Backend.Ollama, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      %{"input" => input} = Jason.decode!(body)
      Req.Test.json(conn, %{"embeddings" => vectors_fun.(length(input))})
    end)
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

  test "search/2 filters out results from other companies", %{filing: filing} do
    html = "<html><body><p>NVIDIA designs GPUs for gaming and AI.</p></body></html>"
    {:ok, _} = RAG.ingest_filing(filing, html)

    {:ok, other_company} =
      Companies.create_company(%{cik: "0000320193", name: "Apple Inc.", ticker: "AAPL"})

    assert {:ok, []} = RAG.search("GPUs", company_id: other_company.id)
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
