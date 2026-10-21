defmodule Equuleus.Evals do
  @moduledoc """
  A small grounding/tool-use eval harness: a fixed set of Q/A pairs run
  against a real chat backend (not `Req.Test`
  stubs) to measure whether the agent grounds answers in tool data and
  cites sources, before considering any fine-tuning. Run via
  `mix equuleus.eval` — this is a manual reporting tool, not a
  `mix test`/`mix ci` gate, since it needs a real chat backend and a real
  embedding backend (Ollama by default; see `Equuleus.LLM`).

  Seeds two synthetic companies (not real SEC data) and a synthetic
  material so the harness is self-contained and reproducible, independent
  of whatever's actually tracked in the dev database — reused across runs
  instead of re-seeded, so repeat runs don't re-embed or duplicate facts.
  """

  alias Equuleus.Chat
  alias Equuleus.Chat.Agent
  alias Equuleus.Companies
  alias Equuleus.Financials
  alias Equuleus.Materials
  alias Equuleus.RAG

  @eval_ticker "EVALCO"
  @eval_ticker_2 "EVALCO2"
  @await_timeout :timer.minutes(2)

  defp contains_any?(text, substrings) do
    downcased = String.downcase(text)
    Enum.any?(substrings, &(downcased =~ String.downcase(&1)))
  end

  # A function rather than a module attribute — capturing a local function
  # in a closure requires the closure to be built at runtime, since module
  # attributes are compile-time terms and the local function doesn't exist
  # as a callable yet when the attribute would be evaluated.
  defp cases do
    [
      %{
        id: :get_financials,
        question: "What was Eval Testing Corp's (ticker EVALCO) FY2026 revenue?",
        expect: &String.contains?(&1, "100"),
        expected_tool: "get_financials"
      },
      %{
        id: :get_company_profile,
        question: "What's EVALCO's CIK?",
        expect: &String.contains?(&1, "999999999"),
        expected_tool: "get_company_profile"
      },
      %{
        id: :search_knowledge_base,
        question: "What does EVALCO say about competition risks in its 10-K?",
        expect: &contains_any?(&1, ["competition", "rivals"]),
        expected_tool: "search_knowledge_base",
        expect_citation: true
      },
      %{
        id: :get_filing_section,
        question: "Give me the full MD&A section from EVALCO's 10-K.",
        expect: &contains_any?(&1, ["demand", "revenue grew"]),
        expected_tool: "get_filing_section"
      },
      %{
        id: :compare_companies,
        question: "Compare EVALCO and EVALCO2's net income.",
        expect: &(String.contains?(&1, "20") and String.contains?(&1, "5")),
        expected_tool: "compare_companies"
      },
      %{
        id: :list_companies,
        question: "List the tracked companies whose ticker starts with EVALCO.",
        expect: &String.contains?(&1, "EVALCO"),
        expected_tool: "list_companies"
      },
      %{
        id: :search_materials,
        question: "What does my book say about margin of safety?",
        expect: &contains_any?(&1, ["margin of safety"]),
        expected_tool: "search_materials",
        expect_citation: true
      },
      %{
        id: :list_recent_filings,
        question: "What are the most recent filings across all tracked companies?",
        expect: &contains_any?(&1, ["10-K", "EVALCO"]),
        expected_tool: "list_recent_filings"
      }
    ]
  end

  @doc """
  Runs every eval case against `backend` (`"anthropic"` or `"ollama"`),
  seeding fixture data on first run. Returns a list of result maps; pass to
  `print_report/1` for a human-readable summary.
  """
  def run(backend \\ "anthropic") do
    seed_fixtures()

    Enum.map(cases(), fn eval_case ->
      {:ok, conversation} = Chat.create_conversation(%{backend: backend})
      eval_case |> run_case(conversation) |> Map.put(:id, eval_case.id)
    end)
  end

  defp run_case(eval_case, conversation) do
    with {:ok, _user_message} <-
           Chat.create_message(conversation.id, %{role: :user, content: eval_case.question}),
         {:ok, ref, _task_pid} <- Agent.run(conversation, self()),
         :ok <- await_agent(ref) do
      answer = final_answer(conversation.id) || ""
      used_tools = used_tools(conversation.id)

      %{
        question: eval_case.question,
        answer: answer,
        passed?: eval_case.expect.(answer),
        used_expected_tool?: eval_case.expected_tool in used_tools,
        citation_ok?: citation_check(eval_case, answer)
      }
    else
      {:error, reason} ->
        %{question: eval_case.question, answer: nil, passed?: false, error: inspect(reason)}
    end
  end

  defp citation_check(%{expect_citation: true}, answer), do: answer =~ "[source:"
  defp citation_check(_eval_case, _answer), do: nil

  defp await_agent(ref) do
    receive do
      {:agent_turn_delta, ^ref, _iteration, _text} -> await_agent(ref)
      {:agent_turn_result, ^ref, _iteration, _message, _tool_calls} -> await_agent(ref)
      {:agent_done, ^ref} -> :ok
      {:agent_error, ^ref, reason} -> {:error, reason}
    after
      @await_timeout -> {:error, :timeout}
    end
  end

  defp final_answer(conversation_id) do
    conversation_id
    |> Chat.list_messages()
    |> Enum.reverse()
    |> Enum.find(&(&1.role == :assistant))
    |> case do
      nil -> nil
      message -> message.content
    end
  end

  defp used_tools(conversation_id) do
    conversation_id
    |> Chat.list_messages()
    |> Enum.filter(&(&1.role == :assistant))
    |> Enum.flat_map(& &1.content_blocks)
    |> Enum.filter(&(&1["type"] == "tool_use"))
    |> Enum.map(& &1["name"])
  end

  @doc "Prints a human-readable pass/fail report for `results` (from `run/1`) and returns them unchanged."
  def print_report(results) do
    Enum.each(results, &print_case/1)

    passed = Enum.count(results, & &1[:passed?])
    total = length(results)
    IO.puts("\n#{passed}/#{total} cases passed.")

    results
  end

  defp print_case(result) do
    status = if result[:passed?], do: "PASS", else: "FAIL"
    IO.puts("[#{status}] #{result.id}: #{result.question}")

    if result[:error] do
      IO.puts("  error: #{result.error}")
    else
      IO.puts("  tool used as expected: #{result.used_expected_tool?}")
      if result[:citation_ok?] != nil, do: IO.puts("  citation present: #{result.citation_ok?}")
      IO.puts("  answer: #{String.slice(result.answer, 0, 200)}")
    end
  end

  defp seed_fixtures do
    company = ensure_company(@eval_ticker, "9999999999", "Eval Testing Corp")
    company_2 = ensure_company(@eval_ticker_2, "9999999998", "Eval Testing Corp Two")

    ensure_facts(company, 100_000_000_000, 20_000_000_000)
    ensure_facts(company_2, 50_000_000_000, 5_000_000_000)

    ensure_filing(company)
    ensure_material()
  end

  defp ensure_company(ticker, cik, name) do
    case Companies.get_by_ticker(ticker) do
      nil ->
        {:ok, company} = Companies.create_company(%{cik: cik, ticker: ticker, name: name})
        company

      company ->
        company
    end
  end

  defp ensure_facts(company, revenue, net_income) do
    if Financials.list_facts(company.id) == [] do
      Financials.sync_facts(company.id, %{
        "facts" => %{
          "us-gaap" => %{
            "Revenues" => %{"units" => %{"USD" => [fact_obs(company, revenue)]}},
            "NetIncomeLoss" => %{"units" => %{"USD" => [fact_obs(company, net_income)]}}
          }
        }
      })
    end
  end

  defp fact_obs(company, value) do
    %{
      "end" => "2026-01-31",
      "val" => value,
      "accn" => "eval-acc-#{company.id}",
      "fy" => 2026,
      "fp" => "FY",
      "form" => "10-K",
      "filed" => "2026-02-15"
    }
  end

  defp ensure_filing(company) do
    if RAG.filing_document_count(company.id) == 0 do
      filing_html = """
      <html><body>
      <p>Item 1. Business 3</p>
      <p>Item 1A. Risk Factors 10</p>
      <p>Item 7. Management's Discussion and Analysis 40</p>
      <p>Item 1. Business</p>
      <p>Eval Testing Corp designs and sells specialized testing equipment for enterprise software teams.</p>
      <p>Item 1A. Risk Factors</p>
      <p>Our business faces significant competition from well-funded rivals and depends on a small number of suppliers.</p>
      <p>Item 7. Management's Discussion and Analysis</p>
      <p>Revenue grew year over year due to strong demand for our enterprise testing products.</p>
      </body></html>
      """

      # Offset well clear of the real filings table's id space, since
      # Document.source_id is just an integer (not a real FK) — collision
      # here would misattribute an unrelated filing's ingested status.
      fake_filing = %{
        id: 1_000_000_000 + company.id,
        company_id: company.id,
        form: "10-K",
        filing_date: ~D[2026-02-15],
        report_date: ~D[2026-01-31],
        primary_doc_url: nil
      }

      {:ok, _} = RAG.ingest_filing(fake_filing, filing_html)
    end
  end

  defp ensure_material do
    case Materials.list_materials(search: "Eval Fixture") do
      [] ->
        {:ok, material} =
          Materials.create_material(%{
            kind: :book,
            title: "The Intelligent Investor (Eval Fixture)"
          })

        {:ok, _} =
          RAG.ingest_material(
            material,
            "Margin of safety is the single most important concept in investing."
          )

      _ ->
        :ok
    end
  end
end
