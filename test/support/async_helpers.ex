defmodule Equuleus.AsyncHelpers do
  @moduledoc """
  Polling helpers for tests that wait on work finishing in another process
  (async tasks messaging a LiveView, GenServer state transitions).
  """

  import ExUnit.Assertions, only: [flunk: 1]

  @doc """
  Calls `fun` until it returns a truthy value, sleeping `interval_ms` between
  attempts, and flunks after `retries` further attempts.
  """
  def eventually(fun, retries \\ 100, interval_ms \\ 20) do
    cond do
      fun.() ->
        true

      retries > 0 ->
        Process.sleep(interval_ms)
        eventually(fun, retries - 1, interval_ms)

      true ->
        flunk("condition was never met")
    end
  end
end
