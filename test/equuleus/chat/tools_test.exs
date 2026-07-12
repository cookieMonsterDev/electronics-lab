defmodule Equuleus.Chat.ToolsTest do
  # SQLite's Sandbox mode doesn't isolate concurrent transactions the way
  # Postgres does (see Equuleus.DataCase's moduledoc), so this runs serialized.
  use Equuleus.DataCase, async: false

  alias Equuleus.Chat.Tools
  alias Equuleus.Companies
  alias Equuleus.Financials
  alias Equuleus.RAG

  setup do
    {:ok, company} =
      Companies.create_company(%{cik: "1045810", name: "NVIDIA Corp", ticker: "NVDA"})

    %{company: company}
  end

  test "definitions/0 covers the first four Phase 3 tools with a name/description/parameters shape" do
    names = Enum.map(Tools.definitions(), & &1.name)

    assert names == [
             "list_companies",
             "get_company_profile",
             "get_financials",
             "search_knowledge_base"
           ]

    for tool <- Tools.definitions() do
      assert is_binary(tool.description) and tool.description != ""
      assert %{"type" => "object", "properties" => _, "required" => _} = tool.parameters
    end
  end

  test "execute/2 list_companies returns tracked companies", %{company: company} do
    assert {:ok, %{companies: [found]}} = Tools.execute("list_companies", %{})
    assert found.ticker == company.ticker
    assert found.cik == company.cik
  end

  test "execute/2 get_company_profile returns profile fields and recent filings", %{
    company: company
  } do
    {:ok, _} =
      Companies.sync_profile(company, %{
        "sic" => "3674",
        "sicDescription" => "Semiconductors",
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

    assert {:ok, profile} = Tools.execute("get_company_profile", %{"ticker" => "NVDA"})
    assert profile.name == "NVIDIA Corp"
    assert profile.sic_description == "Semiconductors"
    assert [%{form: "10-K"}] = profile.recent_filings
  end

  test "execute/2 get_company_profile errors for an unknown ticker" do
    assert {:error, message} = Tools.execute("get_company_profile", %{"ticker" => "NOPE"})
    assert message =~ "NOPE"
  end

  test "execute/2 get_financials returns curated facts, optionally filtered by tag", %{
    company: company
  } do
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

    assert {:ok, %{facts: [fact]}} = Tools.execute("get_financials", %{"ticker" => "NVDA"})
    assert fact.tag == "Revenues"

    assert {:ok, %{facts: [_fact]}} =
             Tools.execute("get_financials", %{"ticker" => "NVDA", "tag" => "Revenues"})

    assert {:ok, %{facts: []}} =
             Tools.execute("get_financials", %{"ticker" => "NVDA", "tag" => "NetIncomeLoss"})
  end

  test "execute/2 search_knowledge_base returns numbered sources for citation", %{
    company: company
  } do
    Req.Test.stub(Equuleus.LLM.Backend.Ollama, fn conn ->
      Req.Test.json(conn, %{"embeddings" => [List.duplicate(0.1, 768)]})
    end)

    {:ok, _} =
      RAG.ingest_filing(
        %{
          id: 1,
          company_id: company.id,
          form: "10-K",
          filing_date: ~D[2026-02-25],
          report_date: ~D[2026-01-25],
          primary_doc_url: "https://example.com/nvda.htm"
        },
        "<html><body><p>NVIDIA designs GPUs for gaming and AI.</p></body></html>"
      )

    assert {:ok, %{sources: [source]}} =
             Tools.execute("search_knowledge_base", %{"query" => "GPUs", "ticker" => "NVDA"})

    assert source.source == 1
    assert source.text =~ "NVIDIA designs GPUs"
  end

  test "execute/2 rejects an unknown tool name" do
    assert {:error, message} = Tools.execute("delete_everything", %{})
    assert message =~ "delete_everything"
  end
end
