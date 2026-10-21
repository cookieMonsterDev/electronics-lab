defmodule Equuleus.Companies do
  @moduledoc """
  Tracked companies: the directory of issuers whose filings feed the RAG
  knowledge base.
  """

  import Ecto.Query, warn: false
  import Equuleus.EctoHelpers, only: [like_escaped: 2]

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
    pattern = EctoHelpers.contains_pattern(term)

    where(
      query,
      [c],
      like_escaped(c.name, ^pattern) or like_escaped(c.ticker, ^pattern) or
        like_escaped(c.cik, ^pattern)
    )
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
      which is normalized through the registered EDGAR data source so existing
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

  # Legacy raw SEC `submissions` map — normalized at the DataSource boundary
  # so contexts only see atom-keyed `Equuleus.DataSource` shapes.
  def sync_profile(%Company{} = company, submissions) when is_map(submissions) do
    source = Equuleus.DataSources.fetch!("edgar")
    profile = source.normalize_profile(submissions)
    filings = source.normalize_filings(submissions, company.cik)
    sync_profile(company, profile, filings)
  end

  defp upsert_filings(%Company{id: company_id}, filings) do
    rows =
      Enum.map(filings, fn filing ->
        %{
          company_id: company_id,
          accession_number: Map.fetch!(filing, :accession_number),
          form: Map.get(filing, :form),
          filing_date: Map.get(filing, :filing_date),
          report_date: Map.get(filing, :report_date),
          primary_document: Map.get(filing, :primary_document),
          primary_doc_url: Map.get(filing, :primary_doc_url),
          size: Map.get(filing, :size),
          is_xbrl: Map.get(filing, :is_xbrl, false)
        }
      end)

    insert_filing_rows(rows)
  end

  # Refresh mutable filing fields on re-sync; leave `processed_at` alone so
  # an already-ingested filing is not re-queued for RAG solely because SEC
  # corrected metadata. `accession_number` is the conflict key (NOT NULL).
  @filing_replace_fields [
    :company_id,
    :form,
    :filing_date,
    :report_date,
    :primary_document,
    :primary_doc_url,
    :size,
    :is_xbrl,
    :updated_at
  ]

  defp insert_filing_rows(rows) do
    EctoHelpers.insert_in_batches(
      rows,
      fn batch ->
        Repo.insert_all(Filing, batch,
          on_conflict: {:replace, @filing_replace_fields},
          conflict_target: [:accession_number]
        )
      end,
      fn {count, _}, total -> total + count end,
      0
    )
  end

  @doc """
  Lists filings for a company, most recent first.

  Options:

    * `:limit` — max rows (omit for all)
    * `:form` — restrict to a filing form (e.g. `"10-K"`)
  """
  def list_filings(company_id, opts \\ []) do
    Filing
    |> where([f], f.company_id == ^company_id)
    |> filter_filing_form(opts[:form])
    |> order_by([f], desc: f.filing_date)
    |> maybe_limit(opts[:limit])
    |> Repo.all()
  end

  @doc "The most recent filing of `form` for `company_id`, or `nil`."
  def get_latest_filing(company_id, form) when is_binary(form) do
    company_id
    |> list_filings(form: form, limit: 1)
    |> List.first()
  end

  defp filter_filing_form(query, nil), do: query
  defp filter_filing_form(query, form), do: where(query, [f], f.form == ^form)

  defp maybe_limit(query, nil), do: query
  defp maybe_limit(query, limit) when is_integer(limit) and limit > 0, do: limit(query, ^limit)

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
  marks each `"queued"` in a single `update_all`. Empty lists are a no-op.
  Callers typically pass only active companies (e.g. the current list view
  without archived).
  """
  def enqueue_sync_all(companies) when is_list(companies) do
    case companies do
      [] ->
        :ok

      companies ->
        ids = Enum.map(companies, & &1.id)

        companies
        |> Enum.map(&Equuleus.Workers.CompanySync.new(%{"company_id" => &1.id}))
        |> Oban.insert_all()

        from(c in Company, where: c.id in ^ids)
        |> Repo.update_all(set: [sync_state: "queued"])

        :ok
    end
  end

  @doc "PubSub topic for a company's sync progress; see `Equuleus.Workers.CompanySync`."
  def sync_topic(company_id), do: "company_sync:#{company_id}"

  def subscribe_to_sync(company_id), do: Phoenix.PubSub.subscribe(@pubsub, sync_topic(company_id))

  @doc "Undoes `subscribe_to_sync/1` for `company_id`."
  def unsubscribe_from_sync(company_id),
    do: Phoenix.PubSub.unsubscribe(@pubsub, sync_topic(company_id))

  def broadcast_sync(company_id, message),
    do: Phoenix.PubSub.broadcast(@pubsub, sync_topic(company_id), message)
end
