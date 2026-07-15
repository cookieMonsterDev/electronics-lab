defmodule Equuleus.Workers.EmbedChunk do
  @moduledoc """
  Re-embeds a batch of existing chunks into `chunk_embeddings` via
  `Equuleus.RAG.reembed_chunks/1` — one embed call per job rather than one
  per chunk, so a bulk re-embed costs a batch's worth of LLM round-trips
  instead of a chunk's worth.

  Normal ingestion (`Equuleus.RAG.ingest_filing/3` et al.) embeds inline
  as part of chunking a new document, so nothing previously enqueued into
  the `:embed` Oban queue (`config/config.exs` provisions it, but until
  this worker it had no consumer). This worker exists specifically for
  bulk re-embedding after `Equuleus.RAG.switch_embedding_dimension/3`
  drops and recreates the `chunk_embeddings` vec0 table at a new width,
  orphaning every existing chunk's vector.
  """

  use Oban.Worker,
    queue: :embed,
    max_attempts: 3,
    unique: [period: 600, fields: [:args], keys: [:chunk_ids], states: :incomplete]

  alias Equuleus.RAG

  @impl true
  def perform(%Oban.Job{args: %{"chunk_ids" => chunk_ids}}) do
    RAG.reembed_chunks(chunk_ids)
  end
end
