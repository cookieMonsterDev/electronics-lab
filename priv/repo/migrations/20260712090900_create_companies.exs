defmodule Equuleus.Repo.Migrations.CreateCompanies do
  use Ecto.Migration

  def change do
    create table(:companies) do
      add :cik, :string, null: false
      add :ticker, :string
      add :name, :string, null: false
      add :exchange, :string
      add :sic, :string
      add :sic_description, :string
      add :fiscal_year_end, :string
      add :website, :string
      add :state_of_incorporation, :string
      add :status, :string, null: false, default: "active"
      add :last_synced_at, :utc_datetime
      add :sync_state, :string, null: false, default: "idle"
      add :sync_error, :string

      timestamps()
    end

    create unique_index(:companies, [:cik])
    create index(:companies, [:ticker])
    create index(:companies, [:status])
  end
end
