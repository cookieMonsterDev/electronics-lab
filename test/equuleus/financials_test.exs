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

    facts = Financials.list_facts(company.id, limit: :all)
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
    assert length(Financials.list_facts(company.id, limit: :all)) == 2
  end

  test "sync_facts/2 dedupes when fiscal_period and accession_number are nil", %{
    company: company
  } do
    # Regression for SQLite UNIQUE + NULL: without coalescing to "", dei /
    # instantaneous facts re-insert on every CompanySync.
    fact = %{
      taxonomy: "dei",
      tag: "EntityPublicFloat",
      unit: "USD",
      value: Decimal.new(4_000_000_000_000),
      end_date: ~D[2026-02-20],
      fiscal_year: 2026,
      fiscal_period: nil,
      form: "10-K",
      filed_date: ~D[2026-02-25],
      accession_number: nil
    }

    assert {:ok, 1} = Financials.sync_facts(company.id, [fact])
    assert {:ok, 0} = Financials.sync_facts(company.id, [fact])

    facts = Financials.list_facts(company.id, limit: :all)
    assert length(facts) == 1
    assert hd(facts).fiscal_period == ""
    assert hd(facts).accession_number == ""
  end

  test "list_facts/2 filters by tag", %{company: company} do
    Financials.sync_facts(company.id, companyfacts_fixture())

    assert [%{tag: "Revenues"}] = Financials.list_facts(company.id, tag: "Revenues")
  end

  test "list_facts/2 caps results by default", %{company: company} do
    observations =
      for i <- 1..150 do
        %{
          taxonomy: "us-gaap",
          tag: "Revenues",
          unit: "USD",
          value: Decimal.new(1_000_000 + i),
          end_date: Date.add(~D[2020-01-01], i),
          fiscal_year: 2020 + rem(i, 5),
          fiscal_period: "FY",
          form: "10-K",
          accession_number: "accn-#{i}"
        }
      end

    assert {:ok, 150} = Financials.sync_facts(company.id, observations)
    assert length(Financials.list_facts(company.id)) == 100
    assert length(Financials.list_facts(company.id, limit: 10)) == 10
    assert length(Financials.list_facts(company.id, limit: :all)) == 150
  end

  test "revenue_history/1 derives FY Revenues from an already-loaded list", %{company: company} do
    facts = [
      build_revenue(company.id, 2018, 10),
      build_revenue(company.id, 2019, 20),
      build_revenue(company.id, 2020, 30),
      build_revenue(company.id, 2021, 40),
      build_revenue(company.id, 2022, 50),
      build_revenue(company.id, 2023, 60),
      build_revenue(company.id, 2024, 70),
      build_revenue(company.id, 2025, 80),
      build_revenue(company.id, 2026, 90),
      %{
        company_id: company.id,
        taxonomy: "us-gaap",
        tag: "Revenues",
        unit: "USD",
        value: Decimal.new(5),
        end_date: ~D[2026-04-01],
        fiscal_year: 2026,
        fiscal_period: "Q1",
        form: "10-Q",
        accession_number: "q1"
      },
      %{
        company_id: company.id,
        taxonomy: "us-gaap",
        tag: "NetIncomeLoss",
        unit: "USD",
        value: Decimal.new(1),
        end_date: ~D[2026-01-25],
        fiscal_year: 2026,
        fiscal_period: "FY",
        form: "10-K",
        accession_number: "ni"
      }
    ]

    history = Financials.revenue_history(facts)
    assert Enum.map(history, & &1.fiscal_year) == [2019, 2020, 2021, 2022, 2023, 2024, 2025, 2026]
    assert Enum.all?(history, &(&1.tag == "Revenues" and &1.fiscal_period == "FY"))
  end

  test "revenue_history/1 loads from company_id when given an integer", %{company: company} do
    assert {:ok, _} = Financials.sync_facts(company.id, companyfacts_fixture())

    assert [%{tag: "Revenues", fiscal_period: "FY", fiscal_year: 2026}] =
             Financials.revenue_history(company.id)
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
    assert length(Financials.list_facts(company.id, limit: :all)) == 1200
  end

  test "sync_facts/2 rolls back the whole batch set on mid-loop failure", %{company: company} do
    good =
      for i <- 1..600 do
        %{
          taxonomy: "us-gaap",
          tag: "Revenues",
          unit: "USD",
          value: Decimal.new(i),
          end_date: Date.add(~D[2020-01-01], i),
          fiscal_year: 2020,
          fiscal_period: "FY",
          form: "10-K",
          accession_number: "good-#{i}"
        }
      end

    # Second batch includes a row that violates NOT NULL on end_date, which
    # raises inside the transaction and must leave zero facts persisted.
    bad_tail = [
      %{
        taxonomy: "us-gaap",
        tag: "Revenues",
        unit: "USD",
        value: Decimal.new(1),
        end_date: nil,
        fiscal_year: 2020,
        fiscal_period: "FY",
        form: "10-K",
        accession_number: "bad-nil-end"
      }
    ]

    assert {:error, _} = Financials.sync_facts(company.id, good ++ bad_tail)
    assert Financials.list_facts(company.id, limit: :all) == []
  end

  defp build_revenue(company_id, year, value) do
    %{
      company_id: company_id,
      taxonomy: "us-gaap",
      tag: "Revenues",
      unit: "USD",
      value: Decimal.new(value),
      end_date: Date.new!(year, 1, 25),
      fiscal_year: year,
      fiscal_period: "FY",
      form: "10-K",
      accession_number: "accn-#{year}"
    }
  end
end
