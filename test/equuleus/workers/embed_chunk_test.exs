defmodule Equuleus.Workers.EmbedChunkTest do
  # Same rationale as Equuleus.RAGTest: SQLite's Sandbox doesn't isolate
  # concurrent transactions the way Postgres does.
  use Equuleus.DataCase, async: false

  alias Equuleus.Materials
  alias Equuleus.RAG
  alias Equuleus.Workers.EmbedChunk

  setup do
    stub_embed(fn count -> List.duplicate(List.duplicate(0.1, 768), count) end)
    :ok
  end

  defp stub_embed(vectors_fun) do
    Req.Test.stub(Equuleus.LLM.Backend.Ollama, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      %{"input" => input} = Jason.decode!(body)
      Req.Test.json(conn, %{"embeddings" => vectors_fun.(length(input))})
    end)
  end

  test "perform/1 re-embeds an existing chunk via Equuleus.RAG.reembed_chunk/1" do
    {:ok, material} = Materials.create_material(%{kind: :note, title: "A note"})
    {:ok, {document, :inserted}} = RAG.ingest_material(material, "Some material text.")
    [chunk] = Repo.preload(document, :chunks).chunks

    stub_embed(fn count -> List.duplicate(List.duplicate(0.9, 768), count) end)

    assert :ok = perform_job(EmbedChunk, %{"chunk_id" => chunk.id})

    assert {:ok, %{rows: [[chunk_id]]}} =
             Ecto.Adapters.SQL.query(
               Repo,
               "SELECT chunk_id FROM chunk_embeddings WHERE chunk_id = ?1",
               [chunk.id]
             )

    assert chunk_id == chunk.id
  end

  test "perform/1 is idempotent — running it twice leaves exactly one row for the chunk" do
    {:ok, material} = Materials.create_material(%{kind: :note, title: "A note"})
    {:ok, {document, :inserted}} = RAG.ingest_material(material, "Some material text.")
    [chunk] = Repo.preload(document, :chunks).chunks

    assert :ok = perform_job(EmbedChunk, %{"chunk_id" => chunk.id})
    assert :ok = perform_job(EmbedChunk, %{"chunk_id" => chunk.id})

    assert {:ok, %{rows: rows}} =
             Ecto.Adapters.SQL.query(
               Repo,
               "SELECT chunk_id FROM chunk_embeddings WHERE chunk_id = ?1",
               [chunk.id]
             )

    assert length(rows) == 1
  end

  test "perform/1 succeeds as a no-op when the chunk no longer exists" do
    assert :ok = perform_job(EmbedChunk, %{"chunk_id" => -1})
  end
end
