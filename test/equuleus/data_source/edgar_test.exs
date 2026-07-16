defmodule Equuleus.DataSource.EdgarTest do
  # Shares the singleton TickerCache ETS table with other suite tests.
  use ExUnit.Case, async: false

  alias Equuleus.Companies.TickerCache
  alias Equuleus.DataSource.Edgar

  setup do
    Req.Test.stub(Equuleus.Edgar, fn conn ->
      Req.Test.json(conn, %{
        "0" => %{"cik_str" => 1_045_810, "ticker" => "NVDA", "title" => "NVIDIA CORP"},
        "1" => %{"cik_str" => 320_193, "ticker" => "AAPL", "title" => "Apple Inc."}
      })
    end)

    Req.Test.allow(Equuleus.Edgar, self(), Process.whereis(TickerCache))
    :ok = TickerCache.refresh()
    :ok
  end

  test "lookup_identifier/1 routes through TickerCache" do
    assert {:ok, [%{ticker: "NVDA", cik: "0001045810", name: "NVIDIA CORP"}]} =
             Edgar.lookup_identifier("NVDA")

    # Cache hit — no second download if we clear the stub allowance / stub
    # and still resolve from ETS.
    Req.Test.stub(Equuleus.Edgar, fn _conn ->
      flunk("lookup_identifier must not re-download company_tickers.json")
    end)

    assert {:ok, [%{ticker: "AAPL"}]} = Edgar.lookup_identifier("apple")
  end
end
