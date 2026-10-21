defmodule Equuleus.RAG.Document do
  @moduledoc """
  A unified RAG source record — one row per ingested filing/material/chat
  upload, deduped by `{source_type, source_id, content_hash}` so re-running
  a sync doesn't re-embed unchanged content for that source, while the same
  text ingested under different sources (e.g. material vs chat upload) stays
  as separate documents. Filings and materials keep a single document:
  re-ingesting changed content replaces it (see `Equuleus.RAG`). `chunks` (and their `chunk_embeddings` vectors)
  hang off this via `document_id`.
  """
  use Ecto.Schema
  import Ecto.Changeset

  schema "documents" do
    field :source_type, Ecto.Enum, values: [:filing, :material, :chat_upload]
    field :source_id, :integer
    field :company_id, :id
    field :title, :string
    field :url, :string
    field :content_hash, :string
    field :token_count, :integer

    has_many :chunks, Equuleus.RAG.Chunk

    timestamps()
  end

  @doc false
  def changeset(document, attrs) do
    document
    |> cast(attrs, [
      :source_type,
      :source_id,
      :company_id,
      :title,
      :url,
      :content_hash,
      :token_count
    ])
    |> validate_required([:source_type, :source_id, :content_hash])
    |> unique_constraint([:source_type, :source_id, :content_hash])
  end
end
