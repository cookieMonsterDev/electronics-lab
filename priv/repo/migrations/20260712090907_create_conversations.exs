defmodule Equuleus.Repo.Migrations.CreateConversations do
  use Ecto.Migration

  def change do
    create table(:conversations) do
      add :title, :string
      add :backend, :string, null: false
      add :model, :string, null: false
      add :system_prompt_override, :text

      timestamps()
    end
  end
end
