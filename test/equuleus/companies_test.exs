defmodule Equuleus.CompaniesTest do
  # SQLite's Sandbox mode doesn't isolate concurrent transactions the way
  # Postgres does (see Equuleus.DataCase's moduledoc), and these tests rely
  # on precise row counts, so this file runs serialized.
  use Equuleus.DataCase, async: false

  alias Equuleus.Companies

  defp company_attrs(attrs) do
    Enum.into(attrs, %{cik: "1045810", name: "NVIDIA CORP", ticker: "NVDA", exchange: "Nasdaq"})
  end

  test "create_company/1 pads the CIK and defaults status/sync_state/source" do
    assert {:ok, company} = Companies.create_company(company_attrs(%{}))

    assert company.cik == "0001045810"
    assert company.status == "active"
    assert company.sync_state == "idle"
    assert company.source == "edgar"
  end

  test "create_company/1 requires cik and name" do
    assert {:error, changeset} = Companies.create_company(%{})
    assert %{cik: ["can't be blank"], name: ["can't be blank"]} = errors_on(changeset)
  end

  test "create_company/1 enforces a unique cik" do
    assert {:ok, _company} = Companies.create_company(company_attrs(%{}))
    assert {:error, changeset} = Companies.create_company(company_attrs(%{name: "NVIDIA (dup)"}))
    assert %{cik: ["has already been taken"]} = errors_on(changeset)
  end

  test "list_companies/1 filters by search across name, ticker, and cik" do
    {:ok, nvidia} = Companies.create_company(company_attrs(%{}))

    {:ok, _apple} =
      Companies.create_company(
        company_attrs(%{cik: "320193", name: "Apple Inc.", ticker: "AAPL"})
      )

    assert [found] = Companies.list_companies(search: "nvda")
    assert found.id == nvidia.id

    assert [found] = Companies.list_companies(search: "0001045810")
    assert found.id == nvidia.id
  end

  test "list_companies/1 treats % and _ in the search term literally" do
    {:ok, _nvidia} = Companies.create_company(company_attrs(%{}))

    assert Companies.list_companies(search: "%") == []
    assert Companies.list_companies(search: "N_IDIA") == []
  end

  test "list_companies/1 filters by status and sorts" do
    {:ok, nvidia} = Companies.create_company(company_attrs(%{}))

    {:ok, apple} =
      Companies.create_company(
        company_attrs(%{cik: "320193", name: "Apple Inc.", ticker: "AAPL"})
      )

    {:ok, archived} = Companies.archive_company(apple)

    assert Companies.list_companies(status: :active) |> Enum.map(& &1.id) == [nvidia.id]
    assert Companies.list_companies(status: :archived) |> Enum.map(& &1.id) == [archived.id]

    assert Companies.list_companies(sort_by: :ticker, sort_dir: :asc) |> Enum.map(& &1.ticker) ==
             ["AAPL", "NVDA"]
  end

  test "archive_company/1 and unarchive_company/1 toggle status" do
    {:ok, company} = Companies.create_company(company_attrs(%{}))

    assert {:ok, archived} = Companies.archive_company(company)
    assert archived.status == "archived"

    assert {:ok, active} = Companies.unarchive_company(archived)
    assert active.status == "active"
  end

  test "delete_company/1 removes the company" do
    {:ok, company} = Companies.create_company(company_attrs(%{}))
    assert {:ok, _} = Companies.delete_company(company)
    assert_raise Ecto.NoResultsError, fn -> Companies.get_company!(company.id) end
  end

  defp submissions_fixture do
    %{
      "name" => "NVIDIA CORP",
      "tickers" => ["NVDA"],
      "exchanges" => ["Nasdaq"],
      "sic" => "3674",
      "sicDescription" => "Semiconductors",
      "fiscalYearEnd" => "0131",
      "stateOfIncorporation" => "DE",
      "filings" => %{
        "recent" => %{
          "accessionNumber" => ["0001045810-26-000021", "0001045810-26-000022"],
          "form" => ["10-K", "10-Q"],
          "filingDate" => ["2026-02-25", "2026-05-20"],
          "reportDate" => ["2026-01-25", "2026-04-26"],
          "primaryDocument" => ["nvda-20260125.htm", "nvda-20260426.htm"],
          "size" => [1000, 2000],
          "isXBRL" => [1, 1]
        }
      }
    }
  end

  test "sync_profile/2 updates profile fields and upserts filings" do
    {:ok, company} = Companies.create_company(company_attrs(%{name: "placeholder"}))

    assert {:ok, updated} = Companies.sync_profile(company, submissions_fixture())
    assert updated.name == "NVIDIA CORP"
    assert updated.sic_description == "Semiconductors"
    assert updated.state_of_incorporation == "DE"

    filings = Companies.list_filings(company.id)
    assert length(filings) == 2

    ten_k = Enum.find(filings, &(&1.form == "10-K"))
    assert ten_k.accession_number == "0001045810-26-000021"
    assert ten_k.is_xbrl == true

    assert ten_k.primary_doc_url ==
             "https://www.sec.gov/Archives/edgar/data/1045810/000104581026000021/nvda-20260125.htm"
  end

  test "sync_profile/2 is idempotent for filings already stored" do
    {:ok, company} = Companies.create_company(company_attrs(%{}))

    Companies.sync_profile(company, submissions_fixture())
    Companies.sync_profile(company, submissions_fixture())

    assert length(Companies.list_filings(company.id)) == 2
  end

  test "sync_profile/2 refreshes mutable filing fields on conflict" do
    {:ok, company} = Companies.create_company(company_attrs(%{}))
    Companies.sync_profile(company, submissions_fixture())

    refreshed =
      put_in(submissions_fixture(), ["filings", "recent", "primaryDocument"], [
        "corrected-10k.htm",
        "nvda-20260426.htm"
      ])

    Companies.sync_profile(company, refreshed)

    filings = Companies.list_filings(company.id)
    assert length(filings) == 2

    ten_k = Enum.find(filings, &(&1.form == "10-K"))
    assert ten_k.primary_document == "corrected-10k.htm"

    assert ten_k.primary_doc_url ==
             "https://www.sec.gov/Archives/edgar/data/1045810/000104581026000021/corrected-10k.htm"
  end

  test "update_sync_state/3 stamps last_synced_at only when turning idle" do
    {:ok, company} = Companies.create_company(company_attrs(%{}))

    assert {:ok, running} = Companies.update_sync_state(company, "running")
    assert running.sync_state == "running"
    assert running.last_synced_at == nil

    assert {:ok, idle} = Companies.update_sync_state(running, "idle")
    assert idle.sync_state == "idle"
    assert idle.last_synced_at != nil
  end

  test "list_recent_filings/1 lists filings across companies, newest first, with company preloaded" do
    {:ok, nvidia} = Companies.create_company(company_attrs(%{}))

    {:ok, apple} =
      Companies.create_company(
        company_attrs(%{cik: "320193", name: "Apple Inc.", ticker: "AAPL"})
      )

    Companies.sync_profile(nvidia, %{
      "filings" => %{
        "recent" => %{
          "accessionNumber" => ["nvda-acc"],
          "form" => ["10-K"],
          "filingDate" => ["2026-01-01"],
          "reportDate" => ["2025-12-31"],
          "primaryDocument" => ["nvda.htm"],
          "size" => [1000],
          "isXBRL" => [1]
        }
      }
    })

    Companies.sync_profile(apple, %{
      "filings" => %{
        "recent" => %{
          "accessionNumber" => ["aapl-acc"],
          "form" => ["10-Q"],
          "filingDate" => ["2026-03-01"],
          "reportDate" => ["2026-02-28"],
          "primaryDocument" => ["aapl.htm"],
          "size" => [2000],
          "isXBRL" => [1]
        }
      }
    })

    assert [most_recent, older] = Companies.list_recent_filings()
    assert most_recent.company.ticker == "AAPL"
    assert older.company.ticker == "NVDA"
  end

  test "list_recent_filings/1 respects the limit" do
    {:ok, company} = Companies.create_company(company_attrs(%{}))

    Companies.sync_profile(company, %{
      "filings" => %{
        "recent" => %{
          "accessionNumber" => ["acc-1", "acc-2"],
          "form" => ["10-K", "10-Q"],
          "filingDate" => ["2026-01-01", "2026-02-01"],
          "reportDate" => ["2025-12-31", "2026-01-31"],
          "primaryDocument" => ["a.htm", "b.htm"],
          "size" => [1000, 1000],
          "isXBRL" => [1, 1]
        }
      }
    })

    assert [_one] = Companies.list_recent_filings(1)
  end

  test "enqueue_sync_all/1 marks every company queued in one shot" do
    {:ok, nvidia} = Companies.create_company(company_attrs(%{}))

    {:ok, apple} =
      Companies.create_company(
        company_attrs(%{cik: "320193", name: "Apple Inc.", ticker: "AAPL"})
      )

    assert :ok = Companies.enqueue_sync_all([nvidia, apple])

    assert Companies.get_company!(nvidia.id).sync_state == "queued"
    assert Companies.get_company!(apple.id).sync_state == "queued"
  end

  test "enqueue_sync_all/1 is a no-op for an empty list" do
    assert :ok = Companies.enqueue_sync_all([])
  end

  test "unsubscribe_from_sync/1 undoes subscribe_to_sync/1" do
    {:ok, company} = Companies.create_company(company_attrs(%{}))

    assert :ok = Companies.subscribe_to_sync(company.id)
    assert :ok = Companies.unsubscribe_from_sync(company.id)

    Companies.broadcast_sync(company.id, {:company_sync, company.id, :done})
    refute_receive {:company_sync, _, _}, 50
  end
end
