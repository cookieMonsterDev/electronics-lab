defmodule Equuleus.Repo.Migrations.ScopeDocumentsContentHashUnique do
  use Ecto.Migration

  def change do
    drop unique_index(:documents, [:content_hash])
    create unique_index(:documents, [:source_type, :source_id, :content_hash])
  end
end
