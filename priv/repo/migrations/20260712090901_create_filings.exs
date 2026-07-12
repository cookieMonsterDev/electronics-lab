defmodule Equuleus.Repo.Migrations.CreateFilings do
  use Ecto.Migration

  def change do
    create table(:filings) do
      add :company_id, references(:companies, on_delete: :delete_all), null: false
      add :accession_number, :string, null: false
      add :form, :string, null: false
      add :filing_date, :date
      add :report_date, :date
      add :primary_document, :string
      add :primary_doc_url, :string
      add :size, :integer
      add :is_xbrl, :boolean, null: false, default: false
      add :processed_at, :utc_datetime

      timestamps()
    end

    create unique_index(:filings, [:accession_number])
    create index(:filings, [:company_id])
    create index(:filings, [:company_id, :form])
  end
end
