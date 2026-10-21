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
  trip — only the brief ETS replace is synchronized. Cold-cache warm-up is
  serialized through a checkout so N concurrent empty-cache searches share
  one download instead of each firing their own. The checked-out process is
  monitored: if it dies mid-download, the checkout passes to the next
  waiting caller (or is released when nobody waits) instead of leaving
  later searches blocked until their call timeout.
  """

  use GenServer

  require Logger

  alias Equuleus.Edgar

  @table :equuleus_ticker_cache
  @call_timeout :timer.minutes(2)

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @doc "Fetch and store the latest ticker -> CIK map from SEC."
  def refresh(server \\ __MODULE__) do
    case GenServer.call(server, :checkout_refresh, @call_timeout) do
      :proceed ->
        case fetch_entries() do
          {:ok, entries} ->
            GenServer.call(server, {:replace_and_checkin, entries}, @call_timeout)

          {:error, _reason} = error ->
            _ = GenServer.call(server, {:checkin_error, error}, @call_timeout)
            error
        end

      result ->
        result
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

    if not ready?() do
      case refresh(server) do
        :ok ->
          :ok

        {:error, reason} ->
          Logger.error("TickerCache: on-demand refresh failed: #{inspect(reason)}")
      end
    end

    do_search(query, limit)
  end

  defp do_search(query, limit) do
    downcased = String.downcase(query)

    :ets.foldl(
      fn {_cik, entry}, acc ->
        if matches?(entry, downcased), do: [entry | acc], else: acc
      end,
      [],
      @table
    )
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
    # `waiters` is newest-first (O(1) prepend); reversed wherever served.
    {:ok, %{refresher: nil, waiters: []}}
  end

  @impl true
  def handle_call(:checkout_refresh, {pid, _tag}, %{refresher: nil} = state) do
    {:reply, :proceed, %{state | refresher: Process.monitor(pid)}}
  end

  def handle_call(:checkout_refresh, from, state) do
    {:noreply, %{state | waiters: [from | state.waiters]}}
  end

  def handle_call({:replace_and_checkin, entries}, _from, state) do
    :ets.delete_all_objects(@table)
    :ets.insert(@table, entries)
    {:reply, :ok, checkin(state, :ok)}
  end

  def handle_call({:checkin_error, error}, _from, state) do
    {:reply, error, checkin(state, error)}
  end

  @impl true
  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{refresher: ref} = state) do
    case Enum.reverse(state.waiters) do
      [] ->
        {:noreply, %{state | refresher: nil}}

      [{pid, _tag} = next | rest] ->
        GenServer.reply(next, :proceed)
        {:noreply, %{refresher: Process.monitor(pid), waiters: Enum.reverse(rest)}}
    end
  end

  def handle_info({:DOWN, _ref, :process, _pid, _reason}, state), do: {:noreply, state}

  defp checkin(state, reply) do
    if state.refresher, do: Process.demonitor(state.refresher, [:flush])
    reply_waiters(state.waiters, reply)
    %{refresher: nil, waiters: []}
  end

  defp reply_waiters(waiters, reply) do
    waiters |> Enum.reverse() |> Enum.each(&GenServer.reply(&1, reply))
  end

  defp fetch_entries do
    case Edgar.company_tickers() do
      {:ok, raw} ->
        entries =
          raw
          |> Map.values()
          |> Enum.flat_map(fn row ->
            case to_entry(row) do
              nil -> []
              entry -> [entry]
            end
          end)

        {:ok, entries}

      {:error, _reason} = error ->
        error
    end
  end

  # Lenient: accept string or atom keys and a few alternate field names so a
  # partial SEC schema change drops bad rows instead of crashing the refresh.
  defp to_entry(row) when is_map(row) do
    cik = entry_field(row, ["cik_str", "cik", :cik_str, :cik])
    ticker = entry_field(row, ["ticker", :ticker])
    title = entry_field(row, ["title", "name", :title, :name])

    if present?(cik) and present?(ticker) and present?(title) do
      padded = Edgar.pad_cik(cik)
      {padded, %{cik: padded, ticker: to_string(ticker), name: to_string(title)}}
    else
      nil
    end
  end

  defp to_entry(_other), do: nil

  defp entry_field(row, keys) do
    Enum.find_value(keys, &Map.get(row, &1))
  end

  defp present?(value) when value in [nil, ""], do: false
  defp present?(_value), do: true
end
