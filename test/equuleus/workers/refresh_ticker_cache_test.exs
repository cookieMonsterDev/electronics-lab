defmodule Equuleus.Workers.RefreshTickerCacheTest do
  use Equuleus.DataCase, async: false

  alias Equuleus.Companies.TickerCache
  alias Equuleus.Workers.RefreshTickerCache

  test "perform/1 refreshes the ticker cache" do
    Req.Test.stub(Equuleus.Edgar, fn conn ->
      Req.Test.json(conn, %{
        "0" => %{"cik_str" => 1_045_810, "ticker" => "NVDA", "title" => "NVIDIA CORP"}
      })
    end)

    # TickerCache.refresh/1 hits Equuleus.Edgar from the persistent, singleton
    # TickerCache process, not this test process, so it needs an allowance.
    Req.Test.allow(Equuleus.Edgar, self(), Process.whereis(TickerCache))

    assert :ok = perform_job(RefreshTickerCache, %{})
    assert [%{ticker: "NVDA"}] = TickerCache.search("NVDA")
  end
end
