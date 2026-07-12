defmodule Equuleus.FinancialsTest do
  use Equuleus.DataCase, async: false

  alias Equuleus.Companies
  alias Equuleus.Financials

  setup do
    {:ok, company} =
      Companies.create_company(%{cik: "1045810", name: "NVIDIA CORP", ticker: "NVDA"})

    %{company: company}
  end

  defp companyfacts_fixture do
    %{
      "facts" => %{
        "us-gaap" => %{
          "Revenues" => %{
            "units" => %{
              "USD" => [
                %{
                  "start" => "2025-01-27",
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
          },
          "SomeUnwantedTag" => %{
            "units" => %{"USD" => [%{"val" => 1, "end" => "2026-01-25", "accn" => "x"}]}
          }
        },
        "dei" => %{
          "EntityPublicFloat" => %{
            "units" => %{
              "USD" => [
                %{
                  "end" => "2026-02-20",
                  "val" => 4.0e12,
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

  test "sync_facts/2 stores only curated tags", %{company: company} do
    assert {:ok, 2} = Financials.sync_facts(company.id, companyfacts_fixture())

    facts = Financials.list_facts(company.id)
    assert Enum.map(facts, & &1.tag) |> Enum.sort() == ["EntityPublicFloat", "Revenues"]

    revenue = Enum.find(facts, &(&1.tag == "Revenues"))
    assert Decimal.equal?(revenue.value, Decimal.new(130_497_000_000))
    assert revenue.fiscal_year == 2026
    assert revenue.end_date == ~D[2026-01-25]
  end

  test "sync_facts/2 is idempotent for the same company/tag/unit/period/accession", %{
    company: company
  } do
    assert {:ok, 2} = Financials.sync_facts(company.id, companyfacts_fixture())
    assert {:ok, 0} = Financials.sync_facts(company.id, companyfacts_fixture())
    assert length(Financials.list_facts(company.id)) == 2
  end

  test "list_facts/2 filters by tag", %{company: company} do
    Financials.sync_facts(company.id, companyfacts_fixture())

    assert [%{tag: "Revenues"}] = Financials.list_facts(company.id, tag: "Revenues")
  end

  test "sync_facts/2 batches large issuers past SQLite's bound-variable limit", %{
    company: company
  } do
    # Regression test: a real company's companyfacts can carry hundreds of
    # historical observations per curated tag. A single unbatched insert_all
    # of a few thousand rows blows past SQLite's 32766 bound-variable cap.
    observations =
      for i <- 1..1200 do
        %{
          "start" => "2020-01-0#{rem(i, 9) + 1}",
          "end" => "2026-01-25",
          "val" => 1_000_000 + i,
          "accn" => "0001045810-26-#{String.pad_leading(to_string(i), 6, "0")}",
          "fy" => 2020 + rem(i, 5),
          "fp" => "FY",
          "form" => "10-K",
          "filed" => "2026-02-25"
        }
      end

    payload = %{
      "facts" => %{"us-gaap" => %{"Revenues" => %{"units" => %{"USD" => observations}}}}
    }

    assert {:ok, 1200} = Financials.sync_facts(company.id, payload)
    assert length(Financials.list_facts(company.id)) == 1200
  end
end
