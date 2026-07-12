defmodule Equuleus.Workers.CompanySync do
  @moduledoc """
  Per-company ingestion: profile + filing history (SEC `submissions`) and
  curated financial facts (SEC `companyfacts`). Broadcasts progress over
  `Equuleus.Companies.sync_topic/1` so `CompanyLive` can show live status.

  Filing text extraction, chunking, and embedding are a separate pipeline
  (`Equuleus.RAG`, added in a later phase) — this worker only syncs
  structured data.
  """

  use Oban.Worker,
    queue: :sync,
    max_attempts: 3,
    unique: [period: 60, states: :incomplete]

  alias Equuleus.Companies
  alias Equuleus.Edgar
  alias Equuleus.Financials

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
           step(company_id, :facts, fn -> Financials.sync_facts(company.id, facts) end) do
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
