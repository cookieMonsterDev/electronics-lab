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

  defp filing_html_fixture,
    do: "<html><body><p>NVIDIA designs GPUs for gaming and AI.</p></body></html>"

  setup do
    {:ok, company} =
      Companies.create_company(%{cik: "1045810", name: "placeholder", ticker: "NVDA"})

    Req.Test.stub(Equuleus.Edgar, fn conn ->
      cond do
        String.contains?(conn.request_path, "companyfacts") ->
          Req.Test.json(conn, companyfacts_fixture())

        String.contains?(conn.request_path, "Archives") ->
          conn
          |> Plug.Conn.put_resp_content_type("text/html")
          |> Plug.Conn.send_resp(200, filing_html_fixture())

        true ->
          Req.Test.json(conn, submissions_fixture())
      end
    end)

    Req.Test.stub(Equuleus.LLM.Backend.Ollama, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      %{"input" => input} = Jason.decode!(body)

      Req.Test.json(conn, %{"embeddings" => Enum.map(input, fn _ -> List.duplicate(0.1, 768) end)})
    end)

    %{company: company}
  end

  test "perform/1 syncs profile, filings, facts, and ingests filings into the knowledge base", %{
    company: company
  } do
    Companies.subscribe_to_sync(company.id)

    assert :ok = perform_job(CompanySync, %{"company_id" => company.id})

    updated = Companies.get_company!(company.id)
    assert updated.name == "NVIDIA CORP"
    assert updated.sync_state == "idle"
    assert updated.last_synced_at != nil

    assert length(Companies.list_filings(company.id)) == 1
    assert length(Financials.list_facts(company.id)) == 1
    assert Equuleus.RAG.filing_document_count(company.id) == 1

    assert_received {:company_sync, _id, {:running, :profile}}
    assert_received {:company_sync, _id, {:done, :profile}}
    assert_received {:company_sync, _id, {:running, :facts}}
    assert_received {:company_sync, _id, {:done, :facts}}
    assert_received {:company_sync, _id, {:running, :filings}}
    assert_received {:company_sync, _id, {:done, :filings}}
    assert_received {:company_sync, _id, :done}
  end

  test "perform/1 is idempotent — a second sync doesn't re-ingest already-embedded filings", %{
    company: company
  } do
    assert :ok = perform_job(CompanySync, %{"company_id" => company.id})
    assert :ok = perform_job(CompanySync, %{"company_id" => company.id})

    assert Equuleus.RAG.filing_document_count(company.id) == 1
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

  test "perform/1 returns {:error, :unknown_source} without raising for a bad source", %{
    company: company
  } do
    {:ok, company} =
      company
      |> Ecto.Changeset.change(%{source: "not-a-real-source"})
      |> Equuleus.Repo.update()

    assert {:error, :unknown_source} =
             perform_job(CompanySync, %{"company_id" => company.id})

    updated = Companies.get_company!(company.id)
    assert updated.sync_state == "error"
  end

  test "perform/1 resets sync_state to error when a phase raises", %{company: company} do
    Req.Test.stub(Equuleus.Edgar, fn _conn ->
      raise "forced sync failure"
    end)

    assert {:error, {:exception, %RuntimeError{message: "forced sync failure"}}} =
             perform_job(CompanySync, %{"company_id" => company.id})

    updated = Companies.get_company!(company.id)
    assert updated.sync_state == "error"
    assert updated.sync_error =~ "forced sync failure"
  end
end
