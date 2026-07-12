defmodule Equuleus.Repo.Migrations.CreateFinancialFacts do
  use Ecto.Migration

  def change do
    create table(:financial_facts) do
      add :company_id, references(:companies, on_delete: :delete_all), null: false
      add :taxonomy, :string, null: false
      add :tag, :string, null: false
      add :unit, :string, null: false
      add :value, :decimal, null: false
      add :start_date, :date
      add :end_date, :date, null: false
      add :fiscal_year, :integer
      add :fiscal_period, :string
      add :form, :string
      add :filed_date, :date
      add :accession_number, :string
      add :frame, :string

      timestamps()
    end

    create index(:financial_facts, [:company_id])
    create index(:financial_facts, [:company_id, :tag])

    create unique_index(
             :financial_facts,
             [:company_id, :taxonomy, :tag, :unit, :end_date, :fiscal_period, :accession_number],
             name: :financial_facts_unique_fact_index
           )
  end
end
