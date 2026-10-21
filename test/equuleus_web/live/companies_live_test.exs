defmodule EquuleusWeb.CompaniesLiveTest do
  # SQLite's Sandbox mode doesn't isolate concurrent transactions the way
  # Postgres does (see Equuleus.DataCase's moduledoc), so this runs serialized.
  use EquuleusWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Equuleus.Companies
  alias Equuleus.Companies.TickerCache

  defp create_company!(attrs) do
    {:ok, company} =
      Companies.create_company(
        Enum.into(attrs, %{cik: "1045810", name: "NVIDIA CORP", ticker: "NVDA"})
      )

    company
  end

  test "lists tracked companies", %{conn: conn} do
    nvidia = create_company!(%{})
    create_company!(%{cik: "320193", name: "Apple Inc.", ticker: "AAPL"})

    {:ok, view, _html} = live(conn, ~p"/companies")

    assert has_element?(view, "#companies-#{nvidia.id}")
    refute has_element?(view, "#companies-empty")
  end

  test "shows an empty state with no companies", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/companies")

    assert has_element?(view, "#companies-empty")
  end

  test "search filters the list via push_patch", %{conn: conn} do
    nvidia = create_company!(%{})
    apple = create_company!(%{cik: "320193", name: "Apple Inc.", ticker: "AAPL"})

    {:ok, view, _html} = live(conn, ~p"/companies")

    view
    |> element("#company-search")
    |> render_keyup(%{"value" => "apple"})

    assert_patch(view, ~p"/companies?#{[search: "apple", sort_by: "name", sort_dir: "asc"]}")
    assert has_element?(view, "#companies-#{apple.id}")
    refute has_element?(view, "#companies-#{nvidia.id}")
  end

  test "clicking a column header toggles sort direction", %{conn: conn} do
    create_company!(%{})
    create_company!(%{cik: "320193", name: "Apple Inc.", ticker: "AAPL"})

    {:ok, view, _html} = live(conn, ~p"/companies")

    view |> element("button[phx-value-field=ticker]") |> render_click()
    assert_patch(view, ~p"/companies?#{[sort_by: "ticker", sort_dir: "asc"]}")

    view |> element("button[phx-value-field=ticker]") |> render_click()
    assert_patch(view, ~p"/companies?#{[sort_by: "ticker", sort_dir: "desc"]}")
  end

  test "adding a company via the ticker search modal", %{conn: conn} do
    Req.Test.stub(Equuleus.Edgar, fn conn ->
      Req.Test.json(conn, %{
        "0" => %{"cik_str" => 1_045_810, "ticker" => "NVDA", "title" => "NVIDIA CORP"}
      })
    end)

    Req.Test.allow(Equuleus.Edgar, self(), Process.whereis(TickerCache))

    {:ok, view, _html} = live(conn, ~p"/companies")

    view |> element("#add-company-button") |> render_click()
    assert has_element?(view, "#add-company-modal[open]")

    view |> element("#add-company-search") |> render_keyup(%{"value" => "nvda"})
    assert has_element?(view, "#ticker-result-0001045810")

    view |> element("#ticker-result-0001045810 button") |> render_click()

    refute has_element?(view, "#add-company-modal[open]")
    assert has_element?(view, "#companies-empty") == false
    assert render(view) =~ "NVIDIA CORP"
  end

  test "shows an error flash when the ticker directory fails to load", %{conn: conn} do
    Req.Test.stub(Equuleus.Edgar, fn conn ->
      Plug.Conn.send_resp(conn, 403, "")
    end)

    Req.Test.allow(Equuleus.Edgar, self(), Process.whereis(TickerCache))
    :ets.delete_all_objects(:equuleus_ticker_cache)

    {:ok, view, _html} = live(conn, ~p"/companies")

    view |> element("#add-company-button") |> render_click()
    view |> element("#add-company-search") |> render_keyup(%{"value" => "nvda"})

    assert render(view) =~ "ticker directory couldn"
  end

  test "archiving and unarchiving toggles the status badge and buttons", %{conn: conn} do
    company = create_company!(%{})

    {:ok, view, _html} = live(conn, ~p"/companies")

    view |> element("button[phx-click=archive][phx-value-id='#{company.id}']") |> render_click()
    assert has_element?(view, "button[phx-click=unarchive][phx-value-id='#{company.id}']")

    view |> element("button[phx-click=unarchive][phx-value-id='#{company.id}']") |> render_click()
    assert has_element?(view, "button[phx-click=archive][phx-value-id='#{company.id}']")
  end

  test "archiving under the Active filter removes the row and updates the count", %{conn: conn} do
    company = create_company!(%{})
    other = create_company!(%{cik: "320193", name: "Apple Inc.", ticker: "AAPL"})

    {:ok, view, _html} = live(conn, ~p"/companies?status=active")

    view |> element("button[phx-click=archive][phx-value-id='#{company.id}']") |> render_click()
    refute has_element?(view, "#companies-#{company.id}")
    assert has_element?(view, "#companies-#{other.id}")

    view |> element("button[phx-click=archive][phx-value-id='#{other.id}']") |> render_click()
    refute has_element?(view, "#companies-#{other.id}")
    assert has_element?(view, "#companies-empty")
  end

  test "unarchiving under the Archived filter removes the row", %{conn: conn} do
    company = create_company!(%{})
    {:ok, _} = Companies.archive_company(company)

    {:ok, view, _html} = live(conn, ~p"/companies?status=archived")

    view |> element("button[phx-click=unarchive][phx-value-id='#{company.id}']") |> render_click()
    refute has_element?(view, "#companies-#{company.id}")
    assert has_element?(view, "#companies-empty")
  end

  test "the ticker search shows an empty state when nothing matches", %{conn: conn} do
    Req.Test.stub(Equuleus.Edgar, fn conn ->
      Req.Test.json(conn, %{
        "0" => %{"cik_str" => 1_045_810, "ticker" => "NVDA", "title" => "NVIDIA CORP"}
      })
    end)

    Req.Test.allow(Equuleus.Edgar, self(), Process.whereis(TickerCache))

    {:ok, view, _html} = live(conn, ~p"/companies")
    view |> element("#add-company-button") |> render_click()
    refute has_element?(view, "#ticker-results-empty")

    view |> element("#add-company-search") |> render_keyup(%{"value" => "zzzzzz"})
    assert has_element?(view, "#ticker-results-empty")
  end

  test "deleting a company removes its row and shows the empty state", %{conn: conn} do
    company = create_company!(%{})

    {:ok, view, _html} = live(conn, ~p"/companies")

    view |> element("button[phx-click=delete][phx-value-id='#{company.id}']") |> render_click()

    refute has_element?(view, "#companies-#{company.id}")
    assert has_element?(view, "#companies-empty")
  end

  test "archiving a company already deleted from another tab shows a flash instead of crashing",
       %{conn: conn} do
    company = create_company!(%{})
    {:ok, view, _html} = live(conn, ~p"/companies")

    {:ok, _} = Companies.delete_company(company)

    render_click(view, "archive", %{"id" => to_string(company.id)})

    assert render(view) =~ "no longer exists"
  end

  test "deleting a company already deleted from another tab shows a flash instead of crashing",
       %{conn: conn} do
    company = create_company!(%{})
    {:ok, view, _html} = live(conn, ~p"/companies")

    {:ok, _} = Companies.delete_company(company)

    render_click(view, "delete", %{"id" => to_string(company.id)})

    assert render(view) =~ "no longer exists"
  end

  test "Update data enqueues a sync job per active company", %{conn: conn} do
    nvidia = create_company!(%{})
    apple = create_company!(%{cik: "320193", name: "Apple Inc.", ticker: "AAPL"})

    archived =
      create_company!(%{cik: "789019", name: "Microsoft", ticker: "MSFT"})
      |> then(fn c ->
        {:ok, c} = Companies.archive_company(c)
        c
      end)

    {:ok, view, _html} = live(conn, ~p"/companies")

    view |> element("#update-data-button") |> render_click()

    assert_enqueued(worker: Equuleus.Workers.CompanySync, args: %{"company_id" => nvidia.id})
    assert_enqueued(worker: Equuleus.Workers.CompanySync, args: %{"company_id" => apple.id})
    refute_enqueued(worker: Equuleus.Workers.CompanySync, args: %{"company_id" => archived.id})

    assert has_element?(view, "#company-#{nvidia.id}-sync", "queued")
    assert has_element?(view, "#company-#{apple.id}-sync", "queued")
  end

  test "Update data does not insert active rows into an archived-only filter", %{conn: conn} do
    active = create_company!(%{})

    archived =
      create_company!(%{cik: "320193", name: "Apple Inc.", ticker: "AAPL"})
      |> then(fn c ->
        {:ok, c} = Companies.archive_company(c)
        c
      end)

    {:ok, view, _html} = live(conn, ~p"/companies?status=archived")

    assert has_element?(view, "#companies-#{archived.id}")
    refute has_element?(view, "#companies-#{active.id}")

    view |> element("#update-data-button") |> render_click()

    assert_enqueued(worker: Equuleus.Workers.CompanySync, args: %{"company_id" => active.id})
    refute has_element?(view, "#companies-#{active.id}")
    assert has_element?(view, "#companies-#{archived.id}")
  end

  test "live-updates a row sync badge when the worker broadcasts progress", %{conn: conn} do
    company = create_company!(%{})

    {:ok, view, _html} = live(conn, ~p"/companies")

    {:ok, company} = Companies.update_sync_state(company, "running")
    Companies.broadcast_sync(company.id, {:company_sync, company.id, {:running, :profile}})

    assert has_element?(view, "#company-#{company.id}-sync", "syncing")

    {:ok, _} = Companies.update_sync_state(company, "idle")
    Companies.broadcast_sync(company.id, {:company_sync, company.id, :done})

    assert has_element?(view, "#company-#{company.id}-sync", "idle")
  end

  test "a sync broadcast drops a row archived elsewhere from the Active filter", %{conn: conn} do
    company = create_company!(%{})

    {:ok, view, _html} = live(conn, ~p"/companies?status=active")
    assert has_element?(view, "#companies-#{company.id}")

    {:ok, _} = Companies.archive_company(company)
    Companies.broadcast_sync(company.id, {:company_sync, company.id, :done})

    refute has_element?(view, "#companies-#{company.id}")
    assert has_element?(view, "#companies-empty")
  end
end
