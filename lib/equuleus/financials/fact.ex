defmodule Equuleus.Financials.Fact do
  use Ecto.Schema

  schema "financial_facts" do
    field :taxonomy, :string
    field :tag, :string
    field :unit, :string
    field :value, :decimal
    field :start_date, :date
    field :end_date, :date
    field :fiscal_year, :integer
    # Empty string (not NULL) so the unique index can dedupe — SQLite treats
    # each NULL as distinct in UNIQUE indexes.
    field :fiscal_period, :string, default: ""
    field :form, :string
    field :filed_date, :date
    field :accession_number, :string, default: ""
    field :frame, :string

    belongs_to :company, Equuleus.Companies.Company

    timestamps()
  end
end
