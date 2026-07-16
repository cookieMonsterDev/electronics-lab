defmodule Equuleus.Repo.Migrations.CoalesceFinancialFactKeys do
  use Ecto.Migration

  # SQLite treats each NULL as distinct in a UNIQUE index, so financial_facts
  # rows with NULL fiscal_period / accession_number (common for dei /
  # instantaneous facts) never conflicted and re-inserted on every
  # CompanySync. Backfill NULLs to the empty-string sentinel that
  # Equuleus.Financials.sync_facts/2 now writes on insert.

  def up do
    execute """
    UPDATE financial_facts
    SET fiscal_period = ''
    WHERE fiscal_period IS NULL
    """

    execute """
    UPDATE financial_facts
    SET accession_number = ''
    WHERE accession_number IS NULL
    """
  end

  def down do
    # Irreversible: we cannot distinguish coalesced "" from originally empty.
    :ok
  end
end
