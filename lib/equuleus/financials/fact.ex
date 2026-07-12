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
    field :fiscal_period, :string
    field :form, :string
    field :filed_date, :date
    field :accession_number, :string
    field :frame, :string

    belongs_to :company, Equuleus.Companies.Company

    timestamps()
  end
end
