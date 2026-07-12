defmodule Equuleus.Repo.Migrations.CreateMaterials do
  use Ecto.Migration

  def change do
    create table(:materials) do
      add :kind, :string, null: false
      add :title, :string, null: false
      add :author, :string
      add :source_url, :string
      add :file_path, :string
      add :status, :string, null: false, default: "pending"
      add :processing_error, :string

      timestamps()
    end

    create index(:materials, [:kind])
    create index(:materials, [:status])
  end
end
