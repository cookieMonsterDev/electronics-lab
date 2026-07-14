defmodule Equuleus.Workers.EmbedChunk do
  @moduledoc """
  Re-embeds a single existing chunk into `chunk_embeddings` via
  `Equuleus.RAG.reembed_chunk/1`.

  Normal ingestion (`Equuleus.RAG.ingest_filing/3` et al.) embeds inline
  as part of chunking a new document, so nothing previously enqueued into
  the `:embed` Oban queue (`config/config.exs` provisions it, but until
  this worker it had no consumer). This worker exists specifically for
  bulk re-embedding after `Equuleus.RAG.switch_embedding_dimension/3`
  drops and recreates the `chunk_embeddings` vec0 table at a new width,
  orphaning every existing chunk's vector.
  """

  use Oban.Worker, queue: :embed, max_attempts: 3

  alias Equuleus.RAG

  @impl true
  def perform(%Oban.Job{args: %{"chunk_id" => chunk_id}}) do
    RAG.reembed_chunk(chunk_id)
  end
end
