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

  test "perform/1 re-embeds a batch of chunks via Equuleus.RAG.reembed_chunks/1" do
    {:ok, material_one} = Materials.create_material(%{kind: :note, title: "Note one"})
    {:ok, {document_one, :inserted}} = RAG.ingest_material(material_one, "First note text.")
    {:ok, material_two} = Materials.create_material(%{kind: :note, title: "Note two"})
    {:ok, {document_two, :inserted}} = RAG.ingest_material(material_two, "Second note text.")

    [chunk_one] = Repo.preload(document_one, :chunks).chunks
    [chunk_two] = Repo.preload(document_two, :chunks).chunks

    stub_embed(fn count -> List.duplicate(List.duplicate(0.9, 768), count) end)

    assert :ok = perform_job(EmbedChunk, %{"chunk_ids" => [chunk_one.id, chunk_two.id]})

    assert {:ok, %{rows: rows}} =
             Ecto.Adapters.SQL.query(Repo, "SELECT chunk_id FROM chunk_embeddings", [])

    assert Enum.sort(List.flatten(rows)) == Enum.sort([chunk_one.id, chunk_two.id])
  end

  test "perform/1 is idempotent — running it twice leaves exactly one row per chunk" do
    {:ok, material} = Materials.create_material(%{kind: :note, title: "A note"})
    {:ok, {document, :inserted}} = RAG.ingest_material(material, "Some material text.")
    [chunk] = Repo.preload(document, :chunks).chunks

    assert :ok = perform_job(EmbedChunk, %{"chunk_ids" => [chunk.id]})
    assert :ok = perform_job(EmbedChunk, %{"chunk_ids" => [chunk.id]})

    assert {:ok, %{rows: rows}} =
             Ecto.Adapters.SQL.query(
               Repo,
               "SELECT chunk_id FROM chunk_embeddings WHERE chunk_id = ?1",
               [chunk.id]
             )

    assert length(rows) == 1
  end

  test "perform/1 succeeds as a no-op when none of the chunks exist" do
    assert :ok = perform_job(EmbedChunk, %{"chunk_ids" => [-1, -2]})
  end

  test "enqueuing the same chunk_ids batch twice while a job is incomplete only creates one job" do
    {:ok, material} = Materials.create_material(%{kind: :note, title: "A note"})
    {:ok, {document, :inserted}} = RAG.ingest_material(material, "Some material text.")
    [chunk] = Repo.preload(document, :chunks).chunks

    assert {:ok, job1} = Oban.insert(EmbedChunk.new(%{"chunk_ids" => [chunk.id]}))
    assert {:ok, job2} = Oban.insert(EmbedChunk.new(%{"chunk_ids" => [chunk.id]}))

    assert job1.id == job2.id
  end
end
