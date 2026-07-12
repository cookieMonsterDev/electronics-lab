defmodule Equuleus.RAGTest do
  # SQLite's Sandbox mode doesn't isolate concurrent transactions the way
  # Postgres does (see Equuleus.DataCase's moduledoc), so this runs serialized.
  use Equuleus.DataCase, async: false

  alias Equuleus.Companies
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
end
