defmodule Equuleus.Repo.Migrations.CreateChunkEmbeddings do
  use Ecto.Migration

  # Embedding dimension is tied to the configured embedding model (see
  # Equuleus.LLM). Changing the model later requires a new vec0 table and a
  # re-embed job, since a virtual table's vector size is fixed at creation.
  @embedding_dimensions 768

  def up do
    execute """
    CREATE VIRTUAL TABLE chunk_embeddings USING vec0(
      chunk_id INTEGER PRIMARY KEY,
      embedding FLOAT[#{@embedding_dimensions}]
    )
    """
  end

  def down do
    execute "DROP TABLE chunk_embeddings"
  end
end
