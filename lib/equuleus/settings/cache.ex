defmodule Equuleus.Settings.Cache do
  @moduledoc """
  Owns the named ETS table backing `Equuleus.Settings` reads.

  The table is `:public` with `read_concurrency: true` so callers can
  lookup/insert directly; this process exists only to create and hold the
  table (ETS tables die with their owner). Restarting the
  `Equuleus.Persistence` subtree therefore wipes the cache — desirable on
  database switch.
  """

  use GenServer

  @table :equuleus_settings_cache

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @doc """
  Returns `{:ok, value}` when `key` is present, or `:miss` when absent or
  the table is temporarily unavailable (e.g. Persistence mid-restart).
  """
  @spec lookup(term()) :: {:ok, term()} | :miss
  def lookup(key) do
    case :ets.lookup(@table, key) do
      [{^key, value}] -> {:ok, value}
      [] -> :miss
    end
  rescue
    ArgumentError -> :miss
  end

  @doc "Stores `value` under `key`. Best-effort if the table is gone."
  @spec put(term(), term()) :: :ok
  def put(key, value) do
    :ets.insert(@table, {key, value})
    :ok
  rescue
    ArgumentError -> :ok
  end

  @doc "Drops every cached settings entry."
  @spec clear() :: :ok
  def clear do
    :ets.delete_all_objects(@table)
    :ok
  rescue
    ArgumentError -> :ok
  end

  @impl true
  def init(_opts) do
    :ets.new(@table, [:named_table, :public, read_concurrency: true])
    {:ok, %{}}
  end
end
