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

  alias Equuleus.Companies
  alias Equuleus.Financials
  alias Equuleus.RAG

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
    }
  ]

  @doc "The backend-neutral tool definitions (name/description/parameters)."
  def definitions, do: @tools

  @doc "Runs a tool by name with its (already-parsed) input, returning `{:ok, data} | {:error, reason}`."
  def execute("list_companies", input), do: list_companies(input)
  def execute("get_company_profile", input), do: get_company_profile(input)
  def execute("get_financials", input), do: get_financials(input)
  def execute("search_knowledge_base", input), do: search_knowledge_base(input)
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
        |> Companies.list_filings()
        |> Enum.take(5)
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

  defp with_company(ticker, fun) do
    case Companies.get_by_ticker(ticker) do
      nil -> {:error, "No tracked company with ticker #{ticker}"}
      company -> fun.(company)
    end
  end
end
