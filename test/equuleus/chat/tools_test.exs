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

  test "definitions/0 covers all tools with a name/description/parameters shape" do
    names = Enum.map(Tools.definitions(), & &1.name)

    assert names == [
             "list_companies",
             "get_company_profile",
             "get_financials",
             "compare_companies",
             "search_knowledge_base",
             "get_filing_section",
             "search_materials",
             "list_recent_filings"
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

  test "execute/2 compare_companies returns each ticker's facts, or an error for untracked ones",
       %{
         company: company
       } do
    {:ok, amd} =
      Companies.create_company(%{
        cik: "0000002488",
        name: "Advanced Micro Devices",
        ticker: "AMD"
      })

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

    Financials.sync_facts(amd.id, %{
      "facts" => %{
        "us-gaap" => %{
          "Revenues" => %{
            "units" => %{
              "USD" => [
                %{
                  "end" => "2025-12-28",
                  "val" => 25_785_000_000,
                  "accn" => "acc2",
                  "fy" => 2025,
                  "fp" => "FY",
                  "form" => "10-K",
                  "filed" => "2026-02-01"
                }
              ]
            }
          }
        }
      }
    })

    assert {:ok, %{comparison: [nvda, amd_row, nope]}} =
             Tools.execute("compare_companies", %{
               "tickers" => ["NVDA", "AMD", "NOPE"],
               "tag" => "Revenues"
             })

    assert nvda.ticker == "NVDA"
    assert nvda.name == "NVIDIA Corp"
    assert [%{value: _}] = nvda.facts

    assert amd_row.ticker == "AMD"
    assert amd_row.name == "Advanced Micro Devices"
    assert [%{value: _}] = amd_row.facts

    assert nope.ticker == "NOPE"
    assert nope.error =~ "NOPE"
  end

  test "execute/2 get_filing_section fetches a named section's full text", %{company: company} do
    Req.Test.stub(Equuleus.LLM.Backend.Ollama, fn conn ->
      Req.Test.json(conn, %{"embeddings" => [List.duplicate(0.1, 768)]})
    end)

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

    html = """
    <html><body>
    <p>Item 1A. Risk Factors 10</p>
    <p>Item 1A. Risk Factors</p>
    <p>Our business faces risks from competition.</p>
    </body></html>
    """

    {:ok, _} = RAG.ingest_filing(filing, html)

    assert {:ok, %{text: text}} =
             Tools.execute("get_filing_section", %{
               "ticker" => "NVDA",
               "form" => "10-K",
               "section" => "risk_factors"
             })

    assert text =~ "competition"
  end

  test "execute/2 get_filing_section errors for an unrecognized section", %{company: company} do
    assert {:error, message} =
             Tools.execute("get_filing_section", %{
               "ticker" => company.ticker,
               "form" => "10-K",
               "section" => "not_a_section"
             })

    assert message =~ "Unknown section"
  end

  test "execute/2 search_materials scopes results to ingested materials", %{company: company} do
    Req.Test.stub(Equuleus.LLM.Backend.Ollama, fn conn ->
      Req.Test.json(conn, %{"embeddings" => [List.duplicate(0.1, 768)]})
    end)

    {:ok, material} =
      Equuleus.Materials.create_material(%{kind: :book, title: "The Intelligent Investor"})

    {:ok, _} = RAG.ingest_material(material, "Margin of safety is the central concept.")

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
        "<html><body><p>NVIDIA designs GPUs for gaming and margin.</p></body></html>"
      )

    assert {:ok, %{sources: [source]}} =
             Tools.execute("search_materials", %{"query" => "margin of safety"})

    assert source.title == "The Intelligent Investor"
  end

  test "execute/2 list_recent_filings lists filings across tracked companies, newest first", %{
    company: company
  } do
    {:ok, _} =
      Companies.sync_profile(company, %{
        "filings" => %{
          "recent" => %{
            "accessionNumber" => ["acc-1", "acc-2"],
            "form" => ["10-K", "10-Q"],
            "filingDate" => ["2026-01-01", "2026-03-01"],
            "reportDate" => ["2025-12-31", "2026-02-28"],
            "primaryDocument" => ["a.htm", "b.htm"],
            "size" => [1000, 2000],
            "isXBRL" => [1, 1]
          }
        }
      })

    assert {:ok, %{filings: [most_recent | _] = filings}} =
             Tools.execute("list_recent_filings", %{})

    assert length(filings) == 2
    assert most_recent.form == "10-Q"
    assert most_recent.ticker == company.ticker
  end

  test "execute/2 rejects an unknown tool name" do
    assert {:error, message} = Tools.execute("delete_everything", %{})
    assert message =~ "delete_everything"
  end

  test "execute/3 returns an error instead of raising on missing or mistyped arguments" do
    for {name, input} <- [
          {"get_company_profile", %{}},
          {"get_financials", %{"ticker" => 42}},
          {"get_financials", %{"ticker" => "NVDA", "tag" => ["Revenues"]}},
          {"compare_companies", %{"tag" => "Revenues"}},
          {"compare_companies", %{"tickers" => "NVDA", "tag" => "Revenues"}},
          {"compare_companies", %{"tickers" => [], "tag" => "Revenues"}},
          {"compare_companies", %{"tickers" => ["NVDA", 1], "tag" => "Revenues"}},
          {"compare_companies", %{"tickers" => ["NVDA"]}},
          {"search_knowledge_base", %{}},
          {"get_filing_section", %{"ticker" => "NVDA", "form" => "10-K"}},
          {"search_materials", %{"query" => nil}},
          {"list_companies", "not a map"}
        ] do
      assert {:error, message} = Tools.execute(name, input), "#{name} #{inspect(input)}"
      assert is_binary(message)
    end
  end

  test "execute/3 list_recent_filings clamps limit to 1..50 and ignores non-integers" do
    for limit <- [-5, 0, 1_000_000, "10", 2.5, nil] do
      assert {:ok, %{filings: []}} = Tools.execute("list_recent_filings", %{"limit" => limit})
    end
  end

  test "execute/3 compare_companies returns at most the latest 12 periods per company", %{
    company: company
  } do
    facts =
      for year <- 2010..2024 do
        %{
          "end" => "#{year}-12-31",
          "val" => year,
          "accn" => "acc-#{year}",
          "fy" => year,
          "fp" => "FY",
          "form" => "10-K",
          "filed" => "#{year + 1}-02-01"
        }
      end

    Financials.sync_facts(company.id, %{
      "facts" => %{"us-gaap" => %{"Revenues" => %{"units" => %{"USD" => facts}}}}
    })

    assert {:ok, %{comparison: [nvda]}} =
             Tools.execute("compare_companies", %{"tickers" => ["NVDA"], "tag" => "Revenues"})

    assert length(nvda.facts) == 12
    assert hd(nvda.facts).fiscal_year == 2024
    assert List.last(nvda.facts).fiscal_year == 2013
  end

  test "execute/3 numbers search sources after the context's citation_offset", %{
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
             Tools.execute("search_knowledge_base", %{"query" => "GPUs"}, %{
               conversation_id: 1,
               citation_offset: 4
             })

    assert source.source == 5
  end
end
