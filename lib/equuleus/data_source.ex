defmodule Equuleus.DataSource do
  @moduledoc """
  Behaviour for pluggable company data sources (SEC EDGAR today; more later).

  Adapters normalize provider payloads at the boundary so
  `Equuleus.Companies` / `Equuleus.Financials` / `Equuleus.Workers.CompanySync`
  never need camelCase SEC field names or Archive URL templates.

  Register implementations in `Equuleus.DataSources`.
  """

  @type capability :: :lookup | :profile | :filings | :financials | :documents

  @type profile :: %{
          optional(:name) => String.t(),
          optional(:ticker) => String.t(),
          optional(:exchange) => String.t(),
          optional(:sic) => String.t() | integer(),
          optional(:sic_description) => String.t(),
          optional(:fiscal_year_end) => String.t(),
          optional(:website) => String.t(),
          optional(:state_of_incorporation) => String.t()
        }

  @type filing :: %{
          accession_number: String.t(),
          form: String.t() | nil,
          filing_date: Date.t() | nil,
          report_date: Date.t() | nil,
          primary_document: String.t() | nil,
          primary_doc_url: String.t() | nil,
          size: integer() | nil,
          is_xbrl: boolean()
        }

  @type financial_fact :: %{
          taxonomy: String.t(),
          tag: String.t(),
          unit: String.t(),
          value: Decimal.t() | nil,
          start_date: Date.t() | nil,
          end_date: Date.t() | nil,
          fiscal_year: integer() | nil,
          fiscal_period: String.t() | nil,
          form: String.t() | nil,
          filed_date: Date.t() | nil,
          accession_number: String.t() | nil,
          frame: String.t() | nil
        }

  @type lookup_result :: %{cik: String.t(), ticker: String.t(), name: String.t()}

  @callback source_name() :: String.t()
  @callback capabilities() :: [capability()]

  @doc "Forms worth ingesting into the RAG knowledge base (e.g. 10-K / 10-Q)."
  @callback ingestible_forms() :: [String.t()]

  @callback lookup_identifier(query :: String.t()) ::
              {:ok, [lookup_result()]} | {:error, term()}

  @callback fetch_profile(identifier :: String.t()) ::
              {:ok, profile()} | {:error, term()}

  @callback fetch_filings(identifier :: String.t()) ::
              {:ok, [filing()]} | {:error, term()}

  @callback fetch_financials(identifier :: String.t()) ::
              {:ok, [financial_fact()]} | {:error, term()}

  @callback filing_document_url(
              cik :: String.t(),
              accession_number :: String.t(),
              primary_document :: String.t()
            ) ::
              String.t() | nil
end
