defmodule Equuleus.Companies.TickerCache do
  @moduledoc """
  In-memory cache of SEC's bulk ticker -> CIK map (`company_tickers.json`),
  used to resolve a ticker/company-name search to a CIK when adding a
  company.

  Refreshed weekly by `Equuleus.Workers.RefreshTickerCache` (see the Oban
  Cron config); if the cache has never been populated (e.g. a fresh install
  before the first cron run), `search/2` warms it on demand.

  HTTP fetch runs *outside* the GenServer `handle_call` so concurrent
  `search/2` lookups are not blocked for the duration of the network round-
  trip — only the brief ETS replace is synchronized.
  """

  use GenServer

  require Logger

  alias Equuleus.Edgar

  @table :equuleus_ticker_cache

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @doc "Fetch and store the latest ticker -> CIK map from SEC."
  def refresh(server \\ __MODULE__) do
    case Edgar.company_tickers() do
      {:ok, raw} ->
        entries = Enum.map(Map.values(raw), &to_entry/1)
        GenServer.call(server, {:replace, entries})

      {:error, _reason} = error ->
        error
    end
  end

  @doc "Whether the cache has been successfully populated at least once."
  def ready? do
    :ets.info(@table) != :undefined and :ets.info(@table, :size) > 0
  end

  @doc """
  Case-insensitive substring search over ticker and company name, returning
  up to `:limit` (default 10) results as `%{cik:, ticker:, name:}` maps.
  """
  def search(query, opts \\ []) do
    server = Keyword.get(opts, :server, __MODULE__)
    limit = Keyword.get(opts, :limit, 10)

    if :ets.info(@table) == :undefined or :ets.info(@table, :size) == 0 do
      case refresh(server) do
        :ok ->
          :ok

        {:error, reason} ->
          Logger.error("TickerCache: on-demand refresh failed: #{inspect(reason)}")
      end
    end

    downcased = String.downcase(query)

    @table
    |> :ets.tab2list()
    |> Enum.map(fn {_cik, entry} -> entry end)
    |> Enum.filter(&matches?(&1, downcased))
    |> Enum.sort_by(& &1.ticker)
    |> Enum.take(limit)
  end

  defp matches?(%{ticker: ticker, name: name}, downcased) do
    String.contains?(String.downcase(ticker), downcased) or
      String.contains?(String.downcase(name), downcased)
  end

  @impl true
  def init(_opts) do
    :ets.new(@table, [:named_table, :public, read_concurrency: true])
    {:ok, %{}}
  end

  @impl true
  def handle_call({:replace, entries}, _from, state) do
    :ets.delete_all_objects(@table)
    :ets.insert(@table, entries)
    {:reply, :ok, state}
  end

  defp to_entry(%{"cik_str" => cik, "ticker" => ticker, "title" => title}) do
    padded = Edgar.pad_cik(cik)
    {padded, %{cik: padded, ticker: ticker, name: title}}
  end
end
