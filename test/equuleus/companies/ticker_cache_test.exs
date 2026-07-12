defmodule Equuleus.Companies.TickerCacheTest do
  # Shares one named ETS table + GenServer with every other test in the
  # suite, so it can't run concurrently with itself.
  use ExUnit.Case, async: false

  alias Equuleus.Companies.TickerCache

  setup do
    Req.Test.stub(Equuleus.Edgar, fn conn ->
      Req.Test.json(conn, %{
        "0" => %{"cik_str" => 1_045_810, "ticker" => "NVDA", "title" => "NVIDIA CORP"},
        "1" => %{"cik_str" => 320_193, "ticker" => "AAPL", "title" => "Apple Inc."}
      })
    end)

    # TickerCache is a persistent, singleton GenServer (not started per-test),
    # so it needs an explicit allowance to see this test process's stub.
    Req.Test.allow(Equuleus.Edgar, self(), Process.whereis(TickerCache))

    :ok
  end

  test "refresh/1 populates the cache and search/2 finds by ticker or name" do
    assert :ok = TickerCache.refresh()

    assert [%{cik: "0001045810", ticker: "NVDA", name: "NVIDIA CORP"}] =
             TickerCache.search("NVDA")

    assert [%{ticker: "AAPL"}] = TickerCache.search("apple")
    assert TickerCache.search("doesnotexist") == []
  end

  test "search/2 warms an empty cache on demand" do
    TickerCache.refresh()
    :ets.delete_all_objects(:equuleus_ticker_cache)

    assert [%{ticker: "NVDA"}] = TickerCache.search("NVDA")
  end
end
