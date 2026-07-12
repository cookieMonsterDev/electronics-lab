defmodule Equuleus.Workers.CompanySyncTest do
  use Equuleus.DataCase, async: false

  alias Equuleus.Companies
  alias Equuleus.Financials
  alias Equuleus.Workers.CompanySync

  defp submissions_fixture do
    %{
      "name" => "NVIDIA CORP",
      "tickers" => ["NVDA"],
      "exchanges" => ["Nasdaq"],
      "sic" => "3674",
      "filings" => %{
        "recent" => %{
          "accessionNumber" => ["0001045810-26-000021"],
          "form" => ["10-K"],
          "filingDate" => ["2026-02-25"],
          "reportDate" => ["2026-01-25"],
          "primaryDocument" => ["nvda-20260125.htm"],
          "size" => [1000],
          "isXBRL" => [1]
        }
      }
    }
  end

  defp companyfacts_fixture do
    %{
      "facts" => %{
        "us-gaap" => %{
          "Revenues" => %{
            "units" => %{
              "USD" => [
                %{
                  "end" => "2026-01-25",
                  "val" => 130_497_000_000,
                  "accn" => "0001045810-26-000021",
                  "fy" => 2026,
                  "fp" => "FY",
                  "form" => "10-K",
                  "filed" => "2026-02-25"
                }
              ]
            }
          }
        }
      }
    }
  end

  setup do
    {:ok, company} =
      Companies.create_company(%{cik: "1045810", name: "placeholder", ticker: "NVDA"})

    Req.Test.stub(Equuleus.Edgar, fn conn ->
      if String.contains?(conn.request_path, "companyfacts") do
        Req.Test.json(conn, companyfacts_fixture())
      else
        Req.Test.json(conn, submissions_fixture())
      end
    end)

    %{company: company}
  end

  test "perform/1 syncs profile, filings, and facts, broadcasting progress", %{company: company} do
    Companies.subscribe_to_sync(company.id)

    assert :ok = perform_job(CompanySync, %{"company_id" => company.id})

    updated = Companies.get_company!(company.id)
    assert updated.name == "NVIDIA CORP"
    assert updated.sync_state == "idle"
    assert updated.last_synced_at != nil

    assert length(Companies.list_filings(company.id)) == 1
    assert length(Financials.list_facts(company.id)) == 1

    assert_received {:company_sync, _id, {:running, :profile}}
    assert_received {:company_sync, _id, {:done, :profile}}
    assert_received {:company_sync, _id, {:running, :facts}}
    assert_received {:company_sync, _id, {:done, :facts}}
    assert_received {:company_sync, _id, :done}
  end

  test "perform/1 marks the company as errored when EDGAR fails", %{company: company} do
    Req.Test.stub(Equuleus.Edgar, fn conn ->
      conn |> Plug.Conn.put_status(500) |> Req.Test.json(%{"error" => "unavailable"})
    end)

    assert {:error, _reason} = perform_job(CompanySync, %{"company_id" => company.id})

    updated = Companies.get_company!(company.id)
    assert updated.sync_state == "error"
    assert updated.sync_error != nil
  end
end
