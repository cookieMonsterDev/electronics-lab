defmodule Equuleus.Edgar.RateLimiterTest do
  use ExUnit.Case, async: true

  alias Equuleus.Edgar.RateLimiter

  test "serializes back-to-back throttle calls with a minimum spacing" do
    name = :"rate_limiter_#{System.unique_integer([:positive])}"
    pid = start_supervised!({RateLimiter, name: name})

    started_at = System.monotonic_time(:millisecond)
    RateLimiter.throttle(pid)
    RateLimiter.throttle(pid)
    elapsed = System.monotonic_time(:millisecond) - started_at

    assert elapsed >= 100
  end

  test "does not wait before the first request" do
    name = :"rate_limiter_#{System.unique_integer([:positive])}"
    pid = start_supervised!({RateLimiter, name: name})

    started_at = System.monotonic_time(:millisecond)
    RateLimiter.throttle(pid)
    elapsed = System.monotonic_time(:millisecond) - started_at

    assert elapsed < 50
  end
end
