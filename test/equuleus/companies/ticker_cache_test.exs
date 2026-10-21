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

  test "refresh/1 skips malformed rows instead of crashing on schema drift" do
    Req.Test.stub(Equuleus.Edgar, fn conn ->
      Req.Test.json(conn, %{
        "0" => %{"cik_str" => 1_045_810, "ticker" => "NVDA", "title" => "NVIDIA CORP"},
        "1" => %{"cik" => 320_193, "ticker" => "AAPL", "name" => "Apple Inc."},
        "2" => %{"ticker" => "BAD"},
        "3" => "not-a-map"
      })
    end)

    assert :ok = TickerCache.refresh()
    assert [%{ticker: "NVDA"}] = TickerCache.search("NVDA")
    assert [%{ticker: "AAPL"}] = TickerCache.search("AAPL")
  end

  test "concurrent cold-cache searches share one refresh" do
    TickerCache.refresh()
    :ets.delete_all_objects(:equuleus_ticker_cache)

    parent = self()
    call_count = :counters.new(1, [])

    Req.Test.stub(Equuleus.Edgar, fn conn ->
      :counters.add(call_count, 1, 1)
      # Hold the response briefly so overlapping search/2 callers contend.
      Process.sleep(50)

      Req.Test.json(conn, %{
        "0" => %{"cik_str" => 1_045_810, "ticker" => "NVDA", "title" => "NVIDIA CORP"}
      })
    end)

    tasks =
      for i <- 1..4 do
        Task.async(fn ->
          Req.Test.allow(Equuleus.Edgar, parent, self())
          result = TickerCache.search("NVDA")
          {i, result}
        end)
      end

    results = Task.await_many(tasks, 5_000)

    assert Enum.all?(results, fn {_i, found} -> match?([%{ticker: "NVDA"}], found) end)
    assert :counters.get(call_count, 1) == 1
  end

  test "a refresher dying mid-download hands the checkout to a waiting caller" do
    parent = self()
    refresher = spawn_checked_out_refresher()

    waiter =
      Task.async(fn ->
        Req.Test.allow(Equuleus.Edgar, parent, self())
        TickerCache.refresh()
      end)

    # Let the waiter queue up behind the stuck refresher before killing it.
    wait_until(fn -> length(:sys.get_state(TickerCache).waiters) == 1 end)
    Process.exit(refresher, :kill)

    assert :ok = Task.await(waiter, 5_000)
    assert %{refresher: nil, waiters: []} = :sys.get_state(TickerCache)
  end

  test "a refresher dying with nobody waiting releases the checkout" do
    refresher = spawn_checked_out_refresher()
    Process.exit(refresher, :kill)

    wait_until(fn -> :sys.get_state(TickerCache).refresher == nil end)
    assert :ok = TickerCache.refresh()
  end

  defp spawn_checked_out_refresher do
    parent = self()

    refresher =
      spawn(fn ->
        send(parent, {:checked_out, GenServer.call(TickerCache, :checkout_refresh)})
        Process.sleep(:infinity)
      end)

    assert_receive {:checked_out, :proceed}
    refresher
  end

  defp wait_until(fun, attempts \\ 100) do
    cond do
      fun.() ->
        :ok

      attempts == 0 ->
        flunk("condition never became true")

      true ->
        Process.sleep(10)
        wait_until(fun, attempts - 1)
    end
  end
end
