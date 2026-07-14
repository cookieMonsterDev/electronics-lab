defmodule Equuleus.Workers.CompanySync do
  @moduledoc """
  Per-company ingestion: profile + filing history (SEC `submissions`),
  curated financial facts (SEC `companyfacts`), and the RAG knowledge base
  (fetch each new 10-K/10-Q's HTML, then chunk + embed it via
  `Equuleus.RAG`). Broadcasts progress over `Equuleus.Companies.sync_topic/1`
  so `CompanyLive` can show live status.
  """

  use Oban.Worker,
    queue: :sync,
    max_attempts: 3,
    unique: [period: 600, fields: [:args], keys: [:company_id], states: :incomplete]

  alias Equuleus.Companies
  alias Equuleus.Edgar
  alias Equuleus.Financials
  alias Equuleus.RAG

  # Forms worth chunking/embedding into the knowledge base — 8-Ks and other
  # event filings aren't curated here.
  @filing_forms ~w(10-K 10-Q)
  # Caps how much a single sync fetches/embeds — the rest catch up on the
  # next "Update data" click, since already-ingested filings are skipped.
  @max_filings_per_sync 5

  @impl true
  def perform(%Oban.Job{args: %{"company_id" => company_id}}) do
    company = Companies.get_company!(company_id)
    {:ok, company} = Companies.update_sync_state(company, "running")

    with {:ok, submissions} <-
           step(company_id, :profile, fn -> Edgar.submissions(company.cik) end),
         {:ok, company} <-
           step(company_id, :profile, fn -> Companies.sync_profile(company, submissions) end),
         {:ok, facts} <- step(company_id, :facts, fn -> Edgar.company_facts(company.cik) end),
         {:ok, _count} <-
           step(company_id, :facts, fn -> Financials.sync_facts(company.id, facts) end),
         {:ok, _count} <-
           step(company_id, :filings, fn -> ingest_filings(company) end) do
      {:ok, _} = Companies.update_sync_state(company, "idle")
      Companies.broadcast_sync(company_id, {:company_sync, company_id, :done})
      :ok
    else
      {:error, reason} ->
        Companies.update_sync_state(company, "error", inspect(reason))
        Companies.broadcast_sync(company_id, {:company_sync, company_id, {:error, reason}})
        {:error, reason}
    end
  end

  defp ingest_filings(company) do
    filings =
      company.id
      |> Companies.list_filings()
      |> Enum.filter(&(&1.form in @filing_forms and not is_nil(&1.primary_doc_url)))

    already_ingested = RAG.ingested_filing_ids(Enum.map(filings, & &1.id))

    filings
    |> Enum.reject(&MapSet.member?(already_ingested, &1.id))
    |> Enum.take(@max_filings_per_sync)
    |> Enum.reduce_while({:ok, 0}, fn filing, {:ok, count} ->
      case ingest_one_filing(filing) do
        {:ok, _} -> {:cont, {:ok, count + 1}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp ingest_one_filing(filing) do
    with {:ok, html} <- Edgar.fetch_document(filing.primary_doc_url) do
      RAG.ingest_filing(filing, html)
    end
  end

  defp step(company_id, name, fun) do
    Companies.broadcast_sync(company_id, {:company_sync, company_id, {:running, name}})

    case fun.() do
      {:ok, _} = ok ->
        Companies.broadcast_sync(company_id, {:company_sync, company_id, {:done, name}})
        ok

      error ->
        error
    end
  end
end
