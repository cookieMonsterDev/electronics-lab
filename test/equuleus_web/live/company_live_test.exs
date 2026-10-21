defmodule EquuleusWeb.CompanyLiveTest do
  # SQLite's Sandbox mode doesn't isolate concurrent transactions the way
  # Postgres does (see Equuleus.DataCase's moduledoc), so this runs serialized.
  use EquuleusWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Equuleus.Companies
  alias Equuleus.Financials

  setup do
    {:ok, company} =
      Companies.create_company(%{
        cik: "1045810",
        name: "NVIDIA CORP",
        ticker: "NVDA",
        exchange: "Nasdaq"
      })

    %{company: company}
  end

  test "renders the company profile", %{conn: conn, company: company} do
    {:ok, view, _html} = live(conn, ~p"/companies/#{company.id}")

    assert has_element?(view, "#profile")
    assert render(view) =~ "NVIDIA CORP"
    assert has_element?(view, "#sync-button")
  end

  test "shows empty states with no facts or filings", %{conn: conn, company: company} do
    {:ok, view, _html} = live(conn, ~p"/companies/#{company.id}")

    assert has_element?(view, "#financials", "No financial facts yet")
    assert has_element?(view, "#filings", "No filings yet")
    assert has_element?(view, "#revenue-chart", "No annual revenue facts yet")
  end

  test "renders financial facts and filings once present", %{conn: conn, company: company} do
    Financials.sync_facts(company.id, %{
      "facts" => %{
        "us-gaap" => %{
          "Revenues" => %{
            "units" => %{
              "USD" => [
                %{
                  "end" => "2026-01-25",
                  "val" => 130_497_000_000,
                  "accn" => "acc1",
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
    })

    Companies.sync_profile(company, %{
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
    })

    {:ok, view, _html} = live(conn, ~p"/companies/#{company.id}")

    assert render(view) =~ "Revenues"
    assert render(view) =~ "$130.5B"
    assert has_element?(view, "#filings a", "View")

    assert has_element?(view, "#revenue-chart svg[aria-label='Revenue by fiscal year']")
    assert has_element?(view, "#revenue-chart path.fill-primary")
    assert render(view) =~ "130.5B"
  end

  test "revenue chart renders one bar per fiscal year, oldest to newest", %{
    conn: conn,
    company: company
  } do
    Financials.sync_facts(company.id, %{
      "facts" => %{
        "us-gaap" => %{
          "Revenues" => %{
            "units" => %{
              "USD" => [
                %{
                  "end" => "2025-01-25",
                  "val" => 100_000_000_000,
                  "accn" => "acc-2025",
                  "fy" => 2025,
                  "fp" => "FY",
                  "form" => "10-K",
                  "filed" => "2025-02-25"
                },
                %{
                  "end" => "2026-01-25",
                  "val" => 130_497_000_000,
                  "accn" => "acc-2026",
                  "fy" => 2026,
                  "fp" => "FY",
                  "form" => "10-K",
                  "filed" => "2026-02-25"
                },
                # A quarterly fact for the same year — chart is annual-only,
                # so this should be excluded rather than adding a third bar.
                %{
                  "end" => "2026-04-26",
                  "val" => 40_000_000_000,
                  "accn" => "acc-q1",
                  "fy" => 2026,
                  "fp" => "Q1",
                  "form" => "10-Q",
                  "filed" => "2026-05-20"
                }
              ]
            }
          }
        }
      }
    })

    {:ok, view, _html} = live(conn, ~p"/companies/#{company.id}")

    html = render(view)
    assert Regex.scan(~r/class="fill-primary"/, html) |> length() == 2
    assert html =~ "130.5B"
  end

  test "formats large USD values, share counts, and per-share values for readability", %{
    conn: conn,
    company: company
  } do
    Financials.sync_facts(company.id, %{
      "facts" => %{
        "us-gaap" => %{
          "Assets" => %{
            "units" => %{
              "USD" => [
                %{
                  "end" => "2026-01-25",
                  "val" => 206_803_000_000,
                  "accn" => "acc1",
                  "fy" => 2026,
                  "fp" => "FY",
                  "form" => "10-K",
                  "filed" => "2026-02-25"
                }
              ]
            }
          },
          "EarningsPerShareDiluted" => %{
            "units" => %{
              "USD/shares" => [
                %{
                  "end" => "2026-01-25",
                  "val" => 4.9,
                  "accn" => "acc1",
                  "fy" => 2026,
                  "fp" => "FY",
                  "form" => "10-K",
                  "filed" => "2026-02-25"
                }
              ]
            }
          }
        },
        "dei" => %{
          "EntityCommonStockSharesOutstanding" => %{
            "units" => %{
              "shares" => [
                %{
                  "end" => "2026-02-20",
                  "val" => 24_300_000_000,
                  "accn" => "acc1",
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
    })

    {:ok, view, _html} = live(conn, ~p"/companies/#{company.id}")

    html = render(view)
    assert html =~ "$206.8B"
    assert html =~ "$4.9"
    assert html =~ "24.3B shares"
  end

  test "clicking Update data enqueues a sync job and shows a syncing state", %{
    conn: conn,
    company: company
  } do
    {:ok, view, _html} = live(conn, ~p"/companies/#{company.id}")

    view |> element("#sync-button") |> render_click()

    assert_enqueued(worker: Equuleus.Workers.CompanySync, args: %{"company_id" => company.id})
    assert has_element?(view, "#sync-button[disabled]")
  end

  test "shows a step line when opened while a sync is already queued or running", %{
    conn: conn,
    company: company
  } do
    {:ok, queued} = Companies.update_sync_state(company, "queued")
    {:ok, view, _html} = live(conn, ~p"/companies/#{company.id}")
    assert has_element?(view, "#company-sync-step", "Queued…")

    {:ok, _running} = Companies.update_sync_state(queued, "running")
    {:ok, view, _html} = live(conn, ~p"/companies/#{company.id}")
    assert has_element?(view, "#company-sync-step", "Syncing…")
  end

  test "live-updates when the sync worker broadcasts progress", %{conn: conn, company: company} do
    {:ok, view, _html} = live(conn, ~p"/companies/#{company.id}")

    Companies.broadcast_sync(company.id, {:company_sync, company.id, {:running, :profile}})
    assert render(view) =~ "Fetching profile"

    {:ok, _} = Companies.update_sync_state(company, "idle")
    Companies.broadcast_sync(company.id, {:company_sync, company.id, :done})

    refute render(view) =~ "Fetching profile"
    assert render(view) =~ "Last synced"
  end

  test "shows the :filings step label and the knowledge-base status per filing", %{
    conn: conn,
    company: company
  } do
    {:ok, _} =
      Companies.sync_profile(company, %{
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
      })

    [filing] = Companies.list_filings(company.id)

    {:ok, view, _html} = live(conn, ~p"/companies/#{company.id}")

    Companies.broadcast_sync(company.id, {:company_sync, company.id, {:running, :filings}})
    assert render(view) =~ "Fetching &amp; embedding filings"

    assert has_element?(view, "#knowledge-base-count", "0 in knowledge base")

    Req.Test.stub(Equuleus.LLM.Backend.Ollama, fn conn ->
      Req.Test.json(conn, %{"embeddings" => [List.duplicate(0.1, 768)]})
    end)

    {:ok, _} =
      Equuleus.RAG.ingest_filing(filing, "<html><body><p>NVIDIA designs GPUs.</p></body></html>")

    Companies.broadcast_sync(company.id, {:company_sync, company.id, :done})

    assert has_element?(view, "#filing-#{filing.id} .badge", "Ingested")
    assert has_element?(view, "#knowledge-base-count", "1 in knowledge base")
  end

  test "visiting a deleted company's page redirects to the list with a flash instead of crashing",
       %{conn: conn, company: company} do
    {:ok, _} = Companies.delete_company(company)

    assert {:error, {:live_redirect, %{to: "/companies"}}} =
             result = live(conn, ~p"/companies/#{company.id}")

    assert {:ok, _view, html} = follow_redirect(result, conn)
    assert html =~ "could not be found"
  end

  test "sync completion after the company was deleted redirects instead of crashing", %{
    conn: conn,
    company: company
  } do
    {:ok, view, _html} = live(conn, ~p"/companies/#{company.id}")

    {:ok, _} = Companies.delete_company(company)
    Companies.broadcast_sync(company.id, {:company_sync, company.id, :done})

    assert_redirect(view, ~p"/companies")
  end
end
