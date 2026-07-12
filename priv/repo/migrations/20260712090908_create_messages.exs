defmodule Equuleus.Repo.Migrations.CreateMessages do
  use Ecto.Migration

  def change do
    create table(:messages) do
      add :conversation_id, references(:conversations, on_delete: :delete_all), null: false
      add :role, :string, null: false
      add :content, :text
      add :content_blocks, {:array, :map}, null: false, default: []
      add :input_tokens, :integer
      add :output_tokens, :integer

      timestamps()
    end

    create index(:messages, [:conversation_id])
  end
end
