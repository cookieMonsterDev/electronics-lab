defmodule Equuleus.Repo.Migrations.AddFilingDateIndexToFilings do
  use Ecto.Migration

  def change do
    create index(:filings, [:filing_date])
  end
end
