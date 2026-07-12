defmodule Equuleus.Companies.Filing do
  use Ecto.Schema
  import Ecto.Changeset

  schema "filings" do
    field :accession_number, :string
    field :form, :string
    field :filing_date, :date
    field :report_date, :date
    field :primary_document, :string
    field :primary_doc_url, :string
    field :size, :integer
    field :is_xbrl, :boolean, default: false
    field :processed_at, :utc_datetime

    belongs_to :company, Equuleus.Companies.Company

    timestamps()
  end

  @doc false
  def changeset(filing, attrs) do
    filing
    |> cast(attrs, [
      :company_id,
      :accession_number,
      :form,
      :filing_date,
      :report_date,
      :primary_document,
      :primary_doc_url,
      :size,
      :is_xbrl,
      :processed_at
    ])
    |> validate_required([:company_id, :accession_number, :form])
    |> unique_constraint(:accession_number)
  end
end
