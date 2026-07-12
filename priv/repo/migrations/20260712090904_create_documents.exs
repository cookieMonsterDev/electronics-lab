defmodule Equuleus.Repo.Migrations.CreateDocuments do
  use Ecto.Migration

  def change do
    create table(:documents) do
      add :source_type, :string, null: false
      add :source_id, :integer, null: false
      add :company_id, references(:companies, on_delete: :nilify_all)
      add :title, :string
      add :url, :string
      add :content_hash, :string, null: false
      add :token_count, :integer

      timestamps()
    end

    create index(:documents, [:company_id])
    create index(:documents, [:source_type, :source_id])
    create unique_index(:documents, [:content_hash])
  end
end
