defmodule Equuleus.Financials do
  @moduledoc """
  Structured XBRL facts (`financial_facts`): curated financial metrics with
  period/form/accession provenance, populated from SEC's companyfacts API by
  `Equuleus.Workers.CompanySync`. This is the precise, tabular counterpart to
  the unstructured filing text in the RAG knowledge base.
  """

  import Ecto.Query, warn: false

  alias Equuleus.EctoHelpers
  alias Equuleus.Financials.Fact
  alias Equuleus.Repo

  # The metrics the agent's get_financials tool and the company dashboard
  # care about, not the full ~600-tag firehose in a company's raw
  # companyfacts payload.
  @curated_tags %{
    "us-gaap" =>
      ~w(Revenues RevenueFromContractWithCustomerExcludingAssessedTax CostOfRevenue GrossProfit
         ResearchAndDevelopmentExpense OperatingIncomeLoss NetIncomeLoss EarningsPerShareBasic
         EarningsPerShareDiluted Assets Liabilities StockholdersEquity
         CashAndCashEquivalentsAtCarryingValue LongTermDebt
         NetCashProvidedByUsedInOperatingActivities PaymentsToAcquirePropertyPlantAndEquipment),
    "dei" => ~w(EntityCommonStockSharesOutstanding EntityPublicFloat)
  }

  # Default page size for list_facts/2 — keeps the get_financials / compare
  # LLM tools from dumping an issuer's entire XBRL history into context.
  # Pass `limit: :all` when a caller genuinely needs every row.
  @default_list_limit 100

  # How many FY revenue points the dashboard trend chart shows.
  @revenue_history_limit 8

  @doc "The curated taxonomy => tags map pulled from companyfacts."
  def curated_tags, do: @curated_tags

  @doc """
  Upserts structured facts for `company_id`.

  Accepts either a list of already-normalized fact maps (from
  `Equuleus.DataSource.fetch_financials/1`) or a legacy raw companyfacts
  payload (`%{"facts" => ...}`), which is normalized through the registered
  EDGAR data source. Returns `{:ok, inserted_count}`.

  Nullable natural-key columns (`fiscal_period`, `accession_number`) are
  coalesced to `""` on insert so SQLite's UNIQUE index can dedupe them —
  SQLite treats each `NULL` as distinct, which would otherwise re-insert
  `dei`/instantaneous facts on every sync.
  """
  def sync_facts(company_id, facts) when is_list(facts) do
    rows =
      Enum.map(facts, fn fact ->
        Map.put(
          %{
            taxonomy: Map.fetch!(fact, :taxonomy),
            tag: Map.fetch!(fact, :tag),
            unit: Map.fetch!(fact, :unit),
            value: Map.get(fact, :value),
            start_date: Map.get(fact, :start_date),
            end_date: Map.get(fact, :end_date),
            fiscal_year: Map.get(fact, :fiscal_year),
            fiscal_period: coalesce_key(Map.get(fact, :fiscal_period)),
            form: Map.get(fact, :form),
            filed_date: Map.get(fact, :filed_date),
            accession_number: coalesce_key(Map.get(fact, :accession_number)),
            frame: Map.get(fact, :frame)
          },
          :company_id,
          company_id
        )
      end)

    insert_facts(rows)
  end

  def sync_facts(company_id, %{"facts" => _} = payload) do
    source = Equuleus.DataSources.fetch!("edgar")
    sync_facts(company_id, source.normalize_financials(payload))
  end

  def sync_facts(_company_id, _payload), do: {:ok, 0}

  defp coalesce_key(nil), do: ""
  defp coalesce_key(value) when is_binary(value), do: value

  defp insert_facts(rows) do
    Repo.transaction(fn ->
      try do
        EctoHelpers.insert_in_batches(
          rows,
          fn batch ->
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
          end,
          fn {count, _}, total -> total + count end,
          0
        )
      rescue
        e -> Repo.rollback(e)
      end
    end)
  end

  @doc """
  Lists facts for a company, most recent period first.

  Options:

    * `:tag` — restrict to a single XBRL tag (e.g. `"Revenues"`)
    * `:limit` — max rows (default #{@default_list_limit}); pass `:all` for uncapped
  """
  def list_facts(company_id, opts \\ []) do
    Fact
    |> where([f], f.company_id == ^company_id)
    |> filter_tag(Keyword.get(opts, :tag))
    |> order_by([f], desc: f.end_date)
    |> maybe_limit(Keyword.get(opts, :limit, @default_list_limit))
    |> Repo.all()
  end

  defp filter_tag(query, nil), do: query
  defp filter_tag(query, tag), do: where(query, [f], f.tag == ^tag)

  defp maybe_limit(query, :all), do: query
  defp maybe_limit(query, limit) when is_integer(limit) and limit > 0, do: limit(query, ^limit)

  @doc """
  Annual (FY) Revenues points for a trend chart: oldest → newest, one per
  fiscal year, capped to the most recent #{@revenue_history_limit}.

  Accepts either an already-loaded fact list (preferred — avoids a second
  query when the caller already has `list_facts/2` results) or a
  `company_id` integer.
  """
  def revenue_history(facts) when is_list(facts) do
    facts
    |> Enum.filter(&(&1.tag == "Revenues" and &1.fiscal_period == "FY"))
    |> Enum.uniq_by(& &1.fiscal_year)
    |> Enum.sort_by(& &1.fiscal_year)
    |> Enum.take(-@revenue_history_limit)
  end

  def revenue_history(company_id) when is_integer(company_id) do
    company_id
    |> list_facts(tag: "Revenues", limit: :all)
    |> revenue_history()
  end
end
