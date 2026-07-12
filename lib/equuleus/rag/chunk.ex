defmodule Equuleus.RAG.Chunk do
  @moduledoc """
  One chunk of a `Equuleus.RAG.Document`'s text. Embedded into the
  `chunk_embeddings` sqlite_vec virtual table, which is queried separately
  via raw SQL — vec0 tables aren't representable as an Ecto schema.
  """
  use Ecto.Schema

  schema "chunks" do
    field :position, :integer
    field :text, :string
    field :token_count, :integer
    field :metadata, :map, default: %{}

    belongs_to :document, Equuleus.RAG.Document

    timestamps()
  end
end
