defmodule Equuleus.Companies do
  @moduledoc """
  Tracked companies: the directory of issuers whose filings feed the RAG
  knowledge base.
  """

  import Ecto.Query, warn: false

  alias Equuleus.Companies.Company
  alias Equuleus.Companies.TickerCache
  alias Equuleus.Repo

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

  @doc "Builds a changeset for form rendering."
  def change_company(%Company{} = company \\ %Company{}, attrs \\ %{}) do
    Company.changeset(company, attrs)
  end

  def create_company(attrs) do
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
end
