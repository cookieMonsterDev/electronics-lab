defmodule Equuleus.Chat.Tools do
  @moduledoc """
  Tool definitions for the chat agent (`Equuleus.Chat.Agent`): a
  backend-neutral name/description/parameters (JSON Schema) per tool,
  converted to each provider's wire format at call time, plus the actual
  `execute/2` implementations grounding answers in the local knowledge base.

  Descriptions state *when* to call each tool, not just what it does —
  models under-trigger tools otherwise. In particular, `get_financials` is
  meant to win over `search_knowledge_base` for anything numeric.
  """

  import Ecto.Query, warn: false

  alias Equuleus.Companies
  alias Equuleus.Companies.Company
  alias Equuleus.Financials
  alias Equuleus.Financials.Fact
  alias Equuleus.RAG
  alias Equuleus.Repo

  @tools [
    %{
      name: "list_companies",
      description:
        "Lists all tracked companies with their ticker, CIK, exchange, and last sync time. " <>
          "Call this when the user asks what companies are tracked, or needs a ticker resolved " <>
          "from a company name.",
      parameters: %{"type" => "object", "properties" => %{}, "required" => []}
    },
    %{
      name: "get_company_profile",
      description:
        "Gets one tracked company's profile (SIC industry code, fiscal year end, state of " <>
          "incorporation, website) and its most recent filing dates. Call this for questions " <>
          "about a company's identity or filing history, not financial numbers.",
      parameters: %{
        "type" => "object",
        "properties" => %{
          "ticker" => %{
            "type" => "string",
            "description" => "The company's stock ticker, e.g. NVDA"
          }
        },
        "required" => ["ticker"]
      }
    },
    %{
      name: "get_financials",
      description:
        "Gets exact structured financial figures (revenue, net income, EPS, assets, etc.) for a " <>
          "tracked company, with period and filing provenance. Always prefer this over " <>
          "search_knowledge_base for numeric questions (\"What was NVDA's FY2026 revenue?\") — " <>
          "it returns precise, sourced numbers instead of prose.",
      parameters: %{
        "type" => "object",
        "properties" => %{
          "ticker" => %{
            "type" => "string",
            "description" => "The company's stock ticker, e.g. NVDA"
          },
          "tag" => %{
            "type" => "string",
            "description" =>
              "Optional XBRL tag to filter to, e.g. Revenues, NetIncomeLoss, Assets. " <>
                "Omit to get all curated tags."
          }
        },
        "required" => ["ticker"]
      }
    },
    %{
      name: "compare_companies",
      description:
        "Compares one financial metric (an XBRL tag, e.g. Revenues, NetIncomeLoss) across " <>
          "several tracked companies side by side. Call this for comparison questions (\"Compare " <>
          "NVDA and AMD's revenue\") instead of calling get_financials once per company — it " <>
          "returns all companies' figures for the same tag in one result.",
      parameters: %{
        "type" => "object",
        "properties" => %{
          "tickers" => %{
            "type" => "array",
            "items" => %{"type" => "string"},
            "description" => "Two or more stock tickers to compare, e.g. [\"NVDA\", \"AMD\"]"
          },
          "tag" => %{
            "type" => "string",
            "description" => "The XBRL tag to compare, e.g. Revenues, NetIncomeLoss, Assets"
          }
        },
        "required" => ["tickers", "tag"]
      }
    },
    %{
      name: "search_knowledge_base",
      description:
        "Searches ingested filing text (Business, Risk Factors, MD&A, Financial Statements " <>
          "sections), materials (books/articles/notes), and files the user attached in this " <>
          "conversation, for relevant passages. Use this for qualitative questions (\"What did " <>
          "NVDA say about competition risks?\") or whenever the user refers to a file they just " <>
          "attached (\"summarize the attached document\"), not for exact numbers — use " <>
          "get_financials for those. Cite results with [source:N] markers using the ids in the " <>
          "response.",
      parameters: %{
        "type" => "object",
        "properties" => %{
          "query" => %{"type" => "string", "description" => "What to search for"},
          "ticker" => %{
            "type" => "string",
            "description" => "Optional ticker to restrict the search to one company"
          }
        },
        "required" => ["query"]
      }
    },
    %{
      name: "get_filing_section",
      description:
        "Fetches a specific named section (Business, Risk Factors, MD&A, or Financial " <>
          "Statements) of a company's most recent filing of a given form, in full — more context " <>
          "than a single search_knowledge_base chunk. Call this when the user wants a whole " <>
          "section summarized or read closely, not just a relevant passage.",
      parameters: %{
        "type" => "object",
        "properties" => %{
          "ticker" => %{
            "type" => "string",
            "description" => "The company's stock ticker, e.g. NVDA"
          },
          "form" => %{
            "type" => "string",
            "description" => "The filing form, e.g. 10-K or 10-Q"
          },
          "section" => %{
            "type" => "string",
            "enum" => ~w(business risk_factors mdna financial_statements),
            "description" =>
              "Which section: business, risk_factors, mdna, or financial_statements"
          }
        },
        "required" => ["ticker", "form", "section"]
      }
    },
    %{
      name: "search_materials",
      description:
        "Vector search scoped to ingested books, articles, and notes (not filings or chat " <>
          "attachments). Call this for learning-oriented questions grounded in the user's " <>
          "reading material, e.g. \"what does my book on value investing say about margin of " <>
          "safety?\" — use search_knowledge_base instead for filing or attachment questions.",
      parameters: %{
        "type" => "object",
        "properties" => %{
          "query" => %{"type" => "string", "description" => "What to search for"}
        },
        "required" => ["query"]
      }
    },
    %{
      name: "list_recent_filings",
      description:
        "Lists the most recently filed filings across all tracked companies, newest first. Call " <>
          "this for \"what's new\" or \"any recent filings\" questions that span the whole " <>
          "tracked portfolio, not a single company.",
      parameters: %{
        "type" => "object",
        "properties" => %{
          "limit" => %{
            "type" => "integer",
            "description" => "Max filings to return (default 10)"
          }
        },
        "required" => []
      }
    }
  ]

  @doc "The backend-neutral tool definitions (name/description/parameters)."
  def definitions, do: @tools

  @doc "Runs a tool by name with its (already-parsed) input, returning `{:ok, data} | {:error, reason}`."
  def execute("list_companies", input), do: list_companies(input)
  def execute("get_company_profile", input), do: get_company_profile(input)
  def execute("get_financials", input), do: get_financials(input)
  def execute("compare_companies", input), do: compare_companies(input)
  def execute("search_knowledge_base", input), do: search_knowledge_base(input)
  def execute("get_filing_section", input), do: get_filing_section(input)
  def execute("search_materials", input), do: search_materials(input)
  def execute("list_recent_filings", input), do: list_recent_filings(input)
  def execute(name, _input), do: {:error, "Unknown tool: #{name}"}

  defp list_companies(_input) do
    companies =
      Enum.map(Companies.list_companies(), fn c ->
        %{
          name: c.name,
          ticker: c.ticker,
          cik: c.cik,
          exchange: c.exchange,
          last_synced_at: c.last_synced_at
        }
      end)

    {:ok, %{companies: companies}}
  end

  defp get_company_profile(%{"ticker" => ticker}) do
    with_company(ticker, fn company ->
      filings =
        company.id
        |> Companies.list_filings(limit: 5)
        |> Enum.map(&%{form: &1.form, filed: &1.filing_date, period: &1.report_date})

      {:ok,
       %{
         name: company.name,
         ticker: company.ticker,
         cik: company.cik,
         sic_description: company.sic_description,
         fiscal_year_end: company.fiscal_year_end,
         state_of_incorporation: company.state_of_incorporation,
         website: company.website,
         recent_filings: filings
       }}
    end)
  end

  defp get_financials(%{"ticker" => ticker} = input) do
    with_company(ticker, fn company ->
      facts =
        Enum.map(Financials.list_facts(company.id, tag: input["tag"]), fn f ->
          %{
            tag: f.tag,
            unit: f.unit,
            value: f.value,
            fiscal_period: f.fiscal_period,
            fiscal_year: f.fiscal_year,
            form: f.form,
            filed_date: f.filed_date
          }
        end)

      {:ok, %{facts: facts}}
    end)
  end

  defp search_knowledge_base(%{"query" => query} = input) do
    opts =
      case input["ticker"] && Companies.get_by_ticker(input["ticker"]) do
        %{id: company_id} -> [company_id: company_id]
        _ -> []
      end

    search_and_format_sources(query, opts)
  end

  defp compare_companies(%{"tickers" => tickers, "tag" => tag}) do
    companies_by_ticker = load_companies_by_ticker(Enum.uniq(tickers))

    facts_by_company_id =
      companies_by_ticker
      |> Map.values()
      |> Enum.map(& &1.id)
      |> load_facts_by_company_ids(tag)

    comparison =
      Enum.map(tickers, fn ticker ->
        case Map.get(companies_by_ticker, ticker) do
          nil ->
            %{ticker: ticker, error: "No tracked company with ticker #{ticker}"}

          company ->
            facts =
              facts_by_company_id
              |> Map.get(company.id, [])
              |> Enum.map(&format_comparison_fact/1)

            %{ticker: ticker, name: company.name, tag: tag, facts: facts}
        end
      end)

    {:ok, %{comparison: comparison}}
  end

  defp load_companies_by_ticker([]), do: %{}

  defp load_companies_by_ticker(tickers) do
    from(c in Company, where: c.ticker in ^tickers)
    |> Repo.all()
    |> Map.new(&{&1.ticker, &1})
  end

  defp load_facts_by_company_ids([], _tag), do: %{}

  defp load_facts_by_company_ids(company_ids, tag) do
    from(f in Fact,
      where: f.company_id in ^company_ids and f.tag == ^tag,
      order_by: [desc: f.end_date]
    )
    |> Repo.all()
    |> Enum.group_by(& &1.company_id)
  end

  defp format_comparison_fact(f) do
    %{
      value: f.value,
      unit: f.unit,
      fiscal_period: f.fiscal_period,
      fiscal_year: f.fiscal_year,
      form: f.form,
      filed_date: f.filed_date
    }
  end

  @filing_sections %{
    "business" => :business,
    "risk_factors" => :risk_factors,
    "mdna" => :mdna,
    "financial_statements" => :financial_statements
  }

  defp get_filing_section(%{"ticker" => ticker, "form" => form, "section" => section}) do
    with {:ok, section_atom} <- fetch_section_atom(section) do
      with_company(ticker, fn company ->
        case Companies.get_latest_filing(company.id, form) do
          nil ->
            {:error, "No #{form} filing found for #{ticker}"}

          filing ->
            case RAG.filing_section(filing.id, section_atom) do
              {:ok, text} -> {:ok, %{ticker: ticker, form: form, section: section, text: text}}
              {:error, :not_ingested} -> {:error, "That filing hasn't been ingested yet"}
              {:error, :section_not_found} -> {:error, "Section not found in that filing"}
            end
        end
      end)
    end
  end

  defp fetch_section_atom(section) do
    case Map.fetch(@filing_sections, section) do
      {:ok, atom} -> {:ok, atom}
      :error -> {:error, "Unknown section: #{section}"}
    end
  end

  defp search_materials(%{"query" => query}) do
    search_and_format_sources(query, source_type: :material)
  end

  defp search_and_format_sources(query, opts) do
    case RAG.search(query, opts) do
      {:ok, results} ->
        sources =
          results
          |> Enum.with_index(1)
          |> Enum.map(fn {%{chunk: chunk, document: document}, i} ->
            %{source: i, text: chunk.text, title: document.title, url: document.url}
          end)

        {:ok, %{sources: sources}}

      {:error, reason} ->
        {:error, inspect(reason)}
    end
  end

  defp list_recent_filings(input) do
    limit = input["limit"] || 10

    filings =
      Enum.map(Companies.list_recent_filings(limit), fn filing ->
        %{
          ticker: filing.company.ticker,
          name: filing.company.name,
          form: filing.form,
          filing_date: filing.filing_date,
          report_date: filing.report_date
        }
      end)

    {:ok, %{filings: filings}}
  end

  defp with_company(ticker, fun) do
    case Companies.get_by_ticker(ticker) do
      nil -> {:error, "No tracked company with ticker #{ticker}"}
      company -> fun.(company)
    end
  end
end
