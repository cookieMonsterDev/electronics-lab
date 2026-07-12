defmodule Equuleus.Financials do
  @moduledoc """
  Structured XBRL facts (`financial_facts`): curated financial metrics with
  period/form/accession provenance, populated from SEC's companyfacts API by
  `Equuleus.Workers.CompanySync`. This is the precise, tabular counterpart to
  the unstructured filing text in the RAG knowledge base.
  """

  import Ecto.Query, warn: false

  alias Equuleus.Financials.Fact
  alias Equuleus.Repo

  # Curated tag list from docs/build-plan.md §4.3 — the metrics the agent's
  # get_financials tool and the company dashboard care about, not the full
  # ~600-tag firehose in a company's raw companyfacts payload.
  @curated_tags %{
    "us-gaap" =>
      ~w(Revenues RevenueFromContractWithCustomerExcludingAssessedTax CostOfRevenue GrossProfit
         ResearchAndDevelopmentExpense OperatingIncomeLoss NetIncomeLoss EarningsPerShareBasic
         EarningsPerShareDiluted Assets Liabilities StockholdersEquity
         CashAndCashEquivalentsAtCarryingValue LongTermDebt
         NetCashProvidedByUsedInOperatingActivities PaymentsToAcquirePropertyPlantAndEquipment),
    "dei" => ~w(EntityCommonStockSharesOutstanding EntityPublicFloat)
  }

  @doc "The curated taxonomy => tags map pulled from companyfacts."
  def curated_tags, do: @curated_tags

  @doc """
  Extracts curated facts from a raw `companyfacts` payload (as returned by
  `Equuleus.Edgar.company_facts/1`) and upserts them for `company_id`.
  Facts already stored for the same company/taxonomy/tag/unit/period/accession
  are left untouched. Returns `{:ok, inserted_count}`.
  """
  def sync_facts(company_id, %{"facts" => facts}) do
    rows =
      for {taxonomy, tags} <- @curated_tags,
          tag <- tags,
          %{"units" => units} <- [facts[taxonomy][tag] || %{}],
          {unit, observations} <- units,
          obs <- observations do
        fact_row(company_id, taxonomy, tag, unit, obs)
      end

    insert_facts(rows)
  end

  def sync_facts(_company_id, _payload), do: {:ok, 0}

  # SQLite caps bound variables per statement at 32766. Each fact row binds
  # 15 columns, so batching keeps every insert_all comfortably under that
  # even for issuers with hundreds of periods across the curated tags.
  @insert_batch_size 500

  defp insert_facts([]), do: {:ok, 0}

  defp insert_facts(rows) do
    now = NaiveDateTime.truncate(NaiveDateTime.utc_now(), :second)
    rows = Enum.map(rows, &Map.merge(&1, %{inserted_at: now, updated_at: now}))

    count =
      rows
      |> Enum.chunk_every(@insert_batch_size)
      |> Enum.reduce(0, fn batch, total ->
        {count, _} =
          Repo.insert_all(Fact, batch,
            on_conflict: :nothing,
            conflict_target: [
              :company_id,
              :taxonomy,
              :tag,
              :unit,
              :end_date,
              :fiscal_period,
              :accession_number
            ]
          )

        total + count
      end)

    {:ok, count}
  end

  defp fact_row(company_id, taxonomy, tag, unit, obs) do
    %{
      company_id: company_id,
      taxonomy: taxonomy,
      tag: tag,
      unit: unit,
      value: to_decimal(obs["val"]),
      start_date: to_date(obs["start"]),
      end_date: to_date(obs["end"]),
      fiscal_year: obs["fy"],
      fiscal_period: obs["fp"],
      form: obs["form"],
      filed_date: to_date(obs["filed"]),
      accession_number: obs["accn"],
      frame: obs["frame"]
    }
  end

  defp to_decimal(val) when is_integer(val), do: Decimal.new(val)
  defp to_decimal(val) when is_float(val), do: Decimal.from_float(val)
  defp to_decimal(_val), do: nil

  defp to_date(nil), do: nil

  defp to_date(str) do
    case Date.from_iso8601(str) do
      {:ok, date} -> date
      {:error, _} -> nil
    end
  end

  @doc "Lists facts for a company, most recent period first, optionally filtered by `:tag`."
  def list_facts(company_id, opts \\ []) do
    Fact
    |> where([f], f.company_id == ^company_id)
    |> filter_tag(Keyword.get(opts, :tag))
    |> order_by([f], desc: f.end_date)
    |> Repo.all()
  end

  defp filter_tag(query, nil), do: query
  defp filter_tag(query, tag), do: where(query, [f], f.tag == ^tag)
end
