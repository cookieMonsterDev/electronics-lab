defmodule Equuleus.Repo.Migrations.AddConversationsUpdatedAtIndex do
  use Ecto.Migration

  def change do
    create index(:conversations, [:updated_at, :id])
  end
end
