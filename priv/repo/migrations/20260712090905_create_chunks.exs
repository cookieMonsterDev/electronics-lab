defmodule Equuleus.Repo.Migrations.CreateChunks do
  use Ecto.Migration

  def change do
    create table(:chunks) do
      add :document_id, references(:documents, on_delete: :delete_all), null: false
      add :position, :integer, null: false
      add :text, :text, null: false
      add :token_count, :integer
      add :metadata, :map, null: false, default: %{}

      timestamps()
    end

    create unique_index(:chunks, [:document_id, :position])
  end
end
