defmodule Equuleus.Repo.Migrations.AddSourceToCompanies do
  use Ecto.Migration

  def change do
    alter table(:companies) do
      add :source, :string, null: false, default: "edgar"
    end
  end
end
