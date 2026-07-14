defmodule Equuleus.DataSource.Edgar do
  @moduledoc """
  SEC EDGAR implementation of `Equuleus.DataSource`. Delegates HTTP to
  `Equuleus.Edgar` (rate limiter + Req.Test stubs stay there) and normalizes
  camelCase companyfacts / submissions payloads at this boundary.
  """
  @behaviour Equuleus.DataSource

  alias Equuleus.EctoHelpers
  alias Equuleus.Edgar
  alias Equuleus.Financials

  @impl true
  def source_name, do: "edgar"

  @impl true
  def capabilities, do: [:lookup, :profile, :filings, :financials, :documents]

  @impl true
  def ingestible_forms, do: ~w(10-K 10-Q)

  @impl true
  def lookup_identifier(query) when is_binary(query) do
    case Edgar.company_tickers() do
      {:ok, raw} ->
        downcased = String.downcase(query)

        results =
          raw
          |> Map.values()
          |> Enum.map(&ticker_entry/1)
          |> Enum.filter(fn %{ticker: ticker, name: name} ->
            String.contains?(String.downcase(ticker), downcased) or
              String.contains?(String.downcase(name), downcased)
          end)
          |> Enum.sort_by(& &1.ticker)
          |> Enum.take(10)

        {:ok, results}

      error ->
        error
    end
  end

  @impl true
  def fetch_profile(cik) do
    with {:ok, submissions} <- Edgar.submissions(cik) do
      {:ok, normalize_profile(submissions)}
    end
  end

  @impl true
  def fetch_filings(cik) do
    with {:ok, submissions} <- Edgar.submissions(cik) do
      {:ok, normalize_filings(submissions, Edgar.pad_cik(cik))}
    end
  end

  @impl true
  def fetch_financials(cik) do
    with {:ok, payload} <- Edgar.company_facts(cik) do
      {:ok, normalize_financials(payload)}
    end
  end

  @impl true
  def filing_document_url(_cik, _accession_number, primary_document)
      when primary_document in [nil, ""],
      do: nil

  def filing_document_url(cik, accession_number, primary_document) do
    cik_no_zeros = cik |> to_string() |> String.trim_leading("0")
    accession_no_dashes = String.replace(accession_number, "-", "")

    "https://www.sec.gov/Archives/edgar/data/#{cik_no_zeros}/#{accession_no_dashes}/#{primary_document}"
  end

  @doc false
  def normalize_profile(submissions) do
    %{
      name: submissions["name"],
      ticker: List.first(submissions["tickers"] || []),
      exchange: List.first(submissions["exchanges"] || []),
      sic: submissions["sic"],
      sic_description: submissions["sicDescription"],
      fiscal_year_end: submissions["fiscalYearEnd"],
      website: submissions["website"],
      state_of_incorporation: submissions["stateOfIncorporation"]
    }
    |> Enum.reject(fn {_key, value} -> value in [nil, ""] end)
    |> Map.new()
  end

  @doc false
  def normalize_filings(submissions, cik) do
    recent = get_in(submissions, ["filings", "recent"]) || %{}
    accession_numbers = recent["accessionNumber"] || []

    accession_numbers
    |> Enum.with_index()
    |> Enum.map(fn {accession_number, i} ->
      primary_document = Enum.at(recent["primaryDocument"] || [], i)

      %{
        accession_number: accession_number,
        form: Enum.at(recent["form"] || [], i),
        filing_date: EctoHelpers.to_date(Enum.at(recent["filingDate"] || [], i)),
        report_date: EctoHelpers.to_date(Enum.at(recent["reportDate"] || [], i)),
        primary_document: primary_document,
        primary_doc_url: filing_document_url(cik, accession_number, primary_document),
        size: Enum.at(recent["size"] || [], i),
        is_xbrl: truthy?(Enum.at(recent["isXBRL"] || [], i))
      }
    end)
  end

  @doc false
  def normalize_financials(%{"facts" => facts}) do
    for {taxonomy, tags} <- Financials.curated_tags(),
        tag <- tags,
        %{"units" => units} <- [facts[taxonomy][tag] || %{}],
        {unit, observations} <- units,
        obs <- observations do
      %{
        taxonomy: taxonomy,
        tag: tag,
        unit: unit,
        value: to_decimal(obs["val"]),
        start_date: EctoHelpers.to_date(obs["start"]),
        end_date: EctoHelpers.to_date(obs["end"]),
        fiscal_year: obs["fy"],
        fiscal_period: obs["fp"],
        form: obs["form"],
        filed_date: EctoHelpers.to_date(obs["filed"]),
        accession_number: obs["accn"],
        frame: obs["frame"]
      }
    end
  end

  def normalize_financials(_payload), do: []

  defp ticker_entry(%{"cik_str" => cik, "ticker" => ticker, "title" => name}) do
    %{cik: Edgar.pad_cik(cik), ticker: ticker, name: name}
  end

  defp ticker_entry(other) when is_map(other) do
    %{
      cik: Edgar.pad_cik(other["cik_str"] || other[:cik_str] || ""),
      ticker: to_string(other["ticker"] || other[:ticker] || ""),
      name: to_string(other["title"] || other[:title] || "")
    }
  end

  defp truthy?(1), do: true
  defp truthy?(true), do: true
  defp truthy?(_other), do: false

  defp to_decimal(val) when is_integer(val), do: Decimal.new(val)
  defp to_decimal(val) when is_float(val), do: Decimal.from_float(val)
  defp to_decimal(_val), do: nil
end
