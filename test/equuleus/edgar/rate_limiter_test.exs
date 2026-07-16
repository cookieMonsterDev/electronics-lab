defmodule Equuleus.Edgar.RateLimiterTest do
  use ExUnit.Case, async: true

  alias Equuleus.Edgar.RateLimiter

  defp throttle_and_wait(pid) do
    wait_ms = RateLimiter.throttle(pid)
    if wait_ms > 0, do: Process.sleep(wait_ms)
    wait_ms
  end

  test "serializes back-to-back throttle calls with a minimum spacing" do
    name = :"rate_limiter_#{System.unique_integer([:positive])}"
    pid = start_supervised!({RateLimiter, name: name})

    started_at = System.monotonic_time(:millisecond)
    throttle_and_wait(pid)
    throttle_and_wait(pid)
    elapsed = System.monotonic_time(:millisecond) - started_at

    assert elapsed >= 100
  end

  test "does not wait before the first request" do
    name = :"rate_limiter_#{System.unique_integer([:positive])}"
    pid = start_supervised!({RateLimiter, name: name})

    started_at = System.monotonic_time(:millisecond)
    assert 0 = RateLimiter.throttle(pid)
    elapsed = System.monotonic_time(:millisecond) - started_at

    assert elapsed < 50
  end

  test "handle_call returns immediately without sleeping in the GenServer" do
    name = :"rate_limiter_#{System.unique_integer([:positive])}"
    pid = start_supervised!({RateLimiter, name: name})

    # Prime so the next reservation must wait.
    assert 0 = RateLimiter.throttle(pid)

    # Concurrent callers should not stall the GenServer mailbox: a third
    # call arriving while others would be sleeping still replies promptly
    # (wait_ms only; sleep is the caller's job).
    parent = self()

    for i <- 1..3 do
      spawn(fn ->
        started = System.monotonic_time(:millisecond)
        wait_ms = RateLimiter.throttle(pid)
        send(parent, {:reserved, i, System.monotonic_time(:millisecond) - started, wait_ms})
      end)
    end

    replies =
      for _ <- 1..3 do
        assert_receive {:reserved, i, call_elapsed, wait_ms}, 500
        {i, call_elapsed, wait_ms}
      end

    assert Enum.all?(replies, fn {_i, call_elapsed, _wait} -> call_elapsed < 50 end)
    assert Enum.any?(replies, fn {_i, _elapsed, wait_ms} -> wait_ms >= 100 end)
  end
end
