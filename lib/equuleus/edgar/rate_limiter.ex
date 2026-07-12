defmodule Equuleus.Edgar.RateLimiter do
  @moduledoc """
  Serializes SEC EDGAR requests to stay within the fair-access policy
  (descriptive User-Agent, no more than ~10 requests/second).

  Every request goes through a single GenServer, which naturally serializes
  callers; each call additionally sleeps just long enough to keep consecutive
  requests spaced out by `@min_interval_ms`.
  """

  use GenServer

  @min_interval_ms 110

  def start_link(opts \\ []) do
    {name, opts} = Keyword.pop(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, nil, Keyword.put(opts, :name, name))
  end

  @doc "Blocks the caller until it's safe to issue another EDGAR request."
  def throttle(server \\ __MODULE__) do
    GenServer.call(server, :throttle, :infinity)
  end

  @impl true
  def init(_), do: {:ok, nil}

  @impl true
  def handle_call(:throttle, _from, last_request_at) do
    now = System.monotonic_time(:millisecond)

    case last_request_at do
      nil -> :ok
      last -> last |> then(&(@min_interval_ms - (now - &1))) |> max(0) |> sleep()
    end

    {:reply, :ok, System.monotonic_time(:millisecond)}
  end

  defp sleep(ms) when ms > 0, do: Process.sleep(ms)
  defp sleep(_ms), do: :ok
end
