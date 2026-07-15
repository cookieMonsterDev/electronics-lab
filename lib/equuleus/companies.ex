defmodule Equuleus.Companies do
  @moduledoc """
  Tracked companies: the directory of issuers whose filings feed the RAG
  knowledge base.
  """

  import Ecto.Query, warn: false

  alias Equuleus.Companies.Company
  alias Equuleus.Companies.Filing
  alias Equuleus.Companies.TickerCache
  alias Equuleus.EctoHelpers
  alias Equuleus.Repo

  @pubsub Equuleus.PubSub

  @doc """
  Lists companies, optionally filtered by `:search` (name/ticker/CIK
  substring) and `:status`, sorted by `:sort_by`/`:sort_dir`.
  """
  def list_companies(opts \\ []) do
    Company
    |> filter_status(Keyword.get(opts, :status))
    |> filter_search(Keyword.get(opts, :search))
    |> sort(Keyword.get(opts, :sort_by, :name), Keyword.get(opts, :sort_dir, :asc))
    |> Repo.all()
  end

  defp filter_status(query, nil), do: query
  defp filter_status(query, status), do: where(query, [c], c.status == ^to_string(status))

  defp filter_search(query, search) when search in [nil, ""], do: query

  defp filter_search(query, term) do
    pattern = "%#{term}%"
    where(query, [c], like(c.name, ^pattern) or like(c.ticker, ^pattern) or like(c.cik, ^pattern))
  end

  @sortable_fields ~w(name ticker cik exchange last_synced_at status)a

  defp sort(query, sort_by, sort_dir)
       when sort_by in @sortable_fields and sort_dir in [:asc, :desc] do
    order_by(query, [c], [{^sort_dir, field(c, ^sort_by)}])
  end

  defp sort(query, _sort_by, _sort_dir), do: order_by(query, [c], asc: c.name)

  def get_company!(id), do: Repo.get!(Company, id)

  @doc """
  Fetches a company by id, or `nil` if it doesn't exist — for call sites
  driven by a client-supplied id (e.g. a LiveView event's `"id"` param)
  where a stale/deleted id (common with two tabs open) should be handled
  gracefully rather than crash the process like `get_company!/1`.
  """
  @spec get_company(String.t() | integer()) :: Company.t() | nil
  def get_company(id), do: Repo.get(Company, id)

  @doc "Looks up a tracked company by its exact ticker, or nil if none matches."
  def get_by_ticker(ticker), do: Repo.get_by(Company, ticker: ticker)

  @doc "Builds a changeset for form rendering."
  def change_company(%Company{} = company \\ %Company{}, attrs \\ %{}) do
    Company.changeset(company, attrs)
  end

  def create_company(attrs) do
    attrs =
      Map.put_new(
        Enum.into(attrs, %{}),
        :source,
        Equuleus.DataSources.default_source()
      )

    %Company{}
    |> Company.changeset(attrs)
    |> Repo.insert()
  end

  @doc "Soft-archive a company, keeping its ingested data."
  def archive_company(%Company{} = company) do
    company |> Company.changeset(%{status: "archived"}) |> Repo.update()
  end

  def unarchive_company(%Company{} = company) do
    company |> Company.changeset(%{status: "active"}) |> Repo.update()
  end

  @doc "Hard-delete a company and its ingested data (via FK cascade)."
  def delete_company(%Company{} = company), do: Repo.delete(company)

  @doc """
  Searches the cached SEC ticker/CIK directory for `query`, e.g. to resolve
  a company to add. See `Equuleus.Companies.TickerCache`.
  """
  def search_tickers(query, opts \\ []), do: TickerCache.search(query, opts)

  @doc "Whether the ticker directory cache has been successfully populated."
  def ticker_directory_ready?, do: TickerCache.ready?()

  @doc """
  Updates a company's profile fields and upserts its filing history.

  Accepts either:

    * a normalized pair — `sync_profile(company, profile_attrs, filings)` where
      `profile_attrs` is an atom-keyed map and `filings` is a list of
      normalized filing maps (`Equuleus.DataSource` shapes), or
    * a legacy raw SEC `submissions` map — `sync_profile(company, submissions)` —
      which is normalized through `Equuleus.DataSource.Edgar` so existing
      fixtures/tests keep working.
  """
  def sync_profile(%Company{} = company, profile_attrs, filings)
      when is_map(profile_attrs) and is_list(filings) do
    Repo.transaction(fn ->
      case company |> Company.changeset(profile_attrs) |> Repo.update() do
        {:ok, updated} ->
          upsert_filings(updated, filings)
          updated

        {:error, changeset} ->
          Repo.rollback(changeset)
      end
    end)
  end

  def sync_profile(%Company{} = company, %{"name" => _} = submissions) do
    alias Equuleus.DataSource.Edgar, as: EdgarSource

    profile = EdgarSource.normalize_profile(submissions)
    filings = EdgarSource.normalize_filings(submissions, company.cik)
    sync_profile(company, profile, filings)
  end

  def sync_profile(%Company{} = company, submissions) when is_map(submissions) do
    alias Equuleus.DataSource.Edgar, as: EdgarSource

    profile = EdgarSource.normalize_profile(submissions)
    filings = EdgarSource.normalize_filings(submissions, company.cik)
    sync_profile(company, profile, filings)
  end

  defp upsert_filings(%Company{id: company_id}, filings) do
    rows =
      Enum.map(filings, fn filing ->
        %{
          company_id: company_id,
          accession_number: filing[:accession_number] || filing["accession_number"],
          form: filing[:form] || filing["form"],
          filing_date: filing[:filing_date] || filing["filing_date"],
          report_date: filing[:report_date] || filing["report_date"],
          primary_document: filing[:primary_document] || filing["primary_document"],
          primary_doc_url: filing[:primary_doc_url] || filing["primary_doc_url"],
          size: filing[:size] || filing["size"],
          is_xbrl: filing[:is_xbrl] || filing["is_xbrl"] || false
        }
      end)

    insert_filing_rows(rows)
  end

  defp insert_filing_rows(rows) do
    EctoHelpers.insert_in_batches(
      rows,
      fn batch ->
        Repo.insert_all(Filing, batch,
          on_conflict: :nothing,
          conflict_target: [:accession_number]
        )
      end,
      fn {count, _}, total -> total + count end,
      0
    )
  end

  @doc "Lists filings for a company, most recent first."
  def list_filings(company_id) do
    Filing
    |> where([f], f.company_id == ^company_id)
    |> order_by([f], desc: f.filing_date)
    |> Repo.all()
  end

  @doc """
  Lists the most recent filings across all tracked companies (most recent
  first), with each filing's `:company` preloaded. Used by the
  `list_recent_filings` agent tool for a cross-company recent-activity feed.
  """
  def list_recent_filings(limit \\ 10) do
    Filing
    |> order_by([f], desc: f.filing_date)
    |> limit(^limit)
    |> preload(:company)
    |> Repo.all()
  end

  @doc "Updates a company's sync_state/sync_error, stamping last_synced_at when it turns idle."
  def update_sync_state(%Company{} = company, sync_state, sync_error \\ nil) do
    attrs = %{sync_state: sync_state, sync_error: sync_error}

    attrs =
      if sync_state == "idle",
        do: Map.put(attrs, :last_synced_at, DateTime.truncate(DateTime.utc_now(), :second)),
        else: attrs

    company |> Company.changeset(attrs) |> Repo.update()
  end

  @doc """
  Enqueues `Equuleus.Workers.CompanySync` for one company and sets its
  sync_state to `"queued"`. Oban's unique constraint (per `company_id`,
  ~10 min) dedupes double-clicks.
  """
  def enqueue_sync(%Company{} = company) do
    {:ok, job} =
      Oban.insert(Equuleus.Workers.CompanySync.new(%{"company_id" => company.id}))

    {:ok, company} = update_sync_state(company, "queued")
    {:ok, job, company}
  end

  @doc """
  Enqueues one `CompanySync` job per company via `Oban.insert_all/1` and
  marks each `"queued"`. Empty lists are a no-op. Callers typically pass
  only active companies (e.g. the current list view without archived).
  """
  def enqueue_sync_all(companies) when is_list(companies) do
    case companies do
      [] ->
        :ok

      companies ->
        companies
        |> Enum.map(&Equuleus.Workers.CompanySync.new(%{"company_id" => &1.id}))
        |> Oban.insert_all()

        Enum.each(companies, fn company ->
          {:ok, _} = update_sync_state(company, "queued")
        end)

        :ok
    end
  end

  @doc "PubSub topic for a company's sync progress; see `Equuleus.Workers.CompanySync`."
  def sync_topic(company_id), do: "company_sync:#{company_id}"

  def subscribe_to_sync(company_id), do: Phoenix.PubSub.subscribe(@pubsub, sync_topic(company_id))

  def broadcast_sync(company_id, message),
    do: Phoenix.PubSub.broadcast(@pubsub, sync_topic(company_id), message)
end
