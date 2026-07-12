defmodule Equuleus.CompaniesTest do
  # SQLite's Sandbox mode doesn't isolate concurrent transactions the way
  # Postgres does (see Equuleus.DataCase's moduledoc), and these tests rely
  # on precise row counts, so this file runs serialized.
  use Equuleus.DataCase, async: false

  alias Equuleus.Companies

  defp company_attrs(attrs) do
    Enum.into(attrs, %{cik: "1045810", name: "NVIDIA CORP", ticker: "NVDA", exchange: "Nasdaq"})
  end

  test "create_company/1 pads the CIK and defaults status/sync_state" do
    assert {:ok, company} = Companies.create_company(company_attrs(%{}))

    assert company.cik == "0001045810"
    assert company.status == "active"
    assert company.sync_state == "idle"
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
end
