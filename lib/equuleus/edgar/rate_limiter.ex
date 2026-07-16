defmodule Equuleus.Edgar.RateLimiter do
  @moduledoc """
  Serializes SEC EDGAR requests to stay within the fair-access policy
  (descriptive User-Agent, no more than ~10 requests/second).

  Every request goes through a single GenServer, which reserves the next
  allowed slot and replies immediately with how long the caller should wait
  (`wait_ms`). Sleeping happens in the *caller*, so the GenServer can keep
  draining its mailbox under concurrent `CompanySync` load.

  Call `throttle/1` again before every attempt — including Req retries —
  so transient backoffs do not burst past the ceiling.
  """

  use GenServer

  @min_interval_ms 110

  def start_link(opts \\ []) do
    {name, opts} = Keyword.pop(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, nil, Keyword.put(opts, :name, name))
  end

  @doc """
  Reserves the next EDGAR request slot and returns how many milliseconds
  the caller must wait before issuing the request.

  Does **not** sleep — callers (e.g. `Equuleus.Edgar`) must
  `Process.sleep/1` the returned `wait_ms` themselves.
  """
  @spec throttle(GenServer.server()) :: non_neg_integer()
  def throttle(server \\ __MODULE__) do
    GenServer.call(server, :throttle, :infinity)
  end

  @impl true
  def init(_), do: {:ok, nil}

  @impl true
  def handle_call(:throttle, _from, next_allowed_at) do
    now = System.monotonic_time(:millisecond)

    wait_ms =
      case next_allowed_at do
        nil -> 0
        next -> max(next - now, 0)
      end

    # Reserve the slot for when this caller will actually fire, so concurrent
    # waiters space themselves from each other rather than from reply time.
    reserved_at = now + wait_ms
    {:reply, wait_ms, reserved_at + @min_interval_ms}
  end
end
