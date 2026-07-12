defmodule EquuleusWeb.CompanyLive do
  use EquuleusWeb, :live_view

  alias Equuleus.Companies
  alias Equuleus.Financials
  alias Equuleus.RAG
  alias Equuleus.Workers.CompanySync

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    company = Companies.get_company!(id)

    if connected?(socket), do: Companies.subscribe_to_sync(company.id)

    {:ok, assign_company_data(socket, company)}
  end

  @impl true
  def handle_event("sync", _params, socket) do
    company = socket.assigns.company

    {:ok, _job} = Oban.insert(CompanySync.new(%{"company_id" => company.id}))
    {:ok, company} = Companies.update_sync_state(company, "queued")

    {:noreply, assign(socket, company: company, syncing_step: :queued)}
  end

  @impl true
  def handle_info({:company_sync, id, message}, %{assigns: %{company: %{id: id}}} = socket) do
    {:noreply, apply_sync_message(socket, message)}
  end

  def handle_info({:company_sync, _other_id, _message}, socket), do: {:noreply, socket}

  defp apply_sync_message(socket, {:running, step}) do
    assign(socket, syncing_step: step)
  end

  defp apply_sync_message(socket, {:done, _step}), do: socket

  defp apply_sync_message(socket, :done) do
    socket
    |> assign_company_data(Companies.get_company!(socket.assigns.company.id))
    |> assign(syncing_step: nil)
    |> put_flash(:info, "Sync complete.")
  end

  defp apply_sync_message(socket, {:error, _reason}) do
    socket
    |> assign_company_data(Companies.get_company!(socket.assigns.company.id))
    |> assign(syncing_step: nil)
    |> put_flash(:error, "Sync failed. See the error below.")
  end

  defp assign_company_data(socket, company) do
    filings = Companies.list_filings(company.id)

    assign(socket,
      page_title: company.name,
      company: company,
      facts: Enum.uniq_by(Financials.list_facts(company.id), & &1.tag),
      filings: filings,
      ingested_filing_ids: RAG.ingested_filing_ids(Enum.map(filings, & &1.id)),
      knowledge_base_document_count: RAG.filing_document_count(company.id),
      syncing_step: socket.assigns[:syncing_step]
    )
  end

  defp syncing?(company), do: company.sync_state in ["queued", "running"]

  defp step_label(:profile), do: "Fetching profile & filings…"
  defp step_label(:facts), do: "Fetching financial facts…"
  defp step_label(:filings), do: "Fetching & embedding filings into the knowledge base…"
  defp step_label(:queued), do: "Queued…"
  defp step_label(nil), do: nil

  # Renders a fact's value in a human-readable form: large USD/share counts
  # get abbreviated (K/M/B/T), per-share amounts (e.g. EPS) stay precise.
  defp format_fact_value(%{unit: "USD", value: value}), do: "$" <> format_scaled(value)
  defp format_fact_value(%{unit: "shares", value: value}), do: format_scaled(value) <> " shares"

  defp format_fact_value(%{unit: "USD/shares", value: value}),
    do: "$" <> format_decimal(value, 2)

  defp format_fact_value(%{unit: unit, value: value}), do: "#{format_decimal(value, 2)} #{unit}"

  defp format_scaled(%Decimal{} = value) do
    float_value = Decimal.to_float(value)
    sign = if float_value < 0, do: "-", else: ""
    abs_value = abs(float_value)

    cond do
      abs_value >= 1.0e12 -> "#{sign}#{format_decimal(abs_value / 1.0e12, 2)}T"
      abs_value >= 1.0e9 -> "#{sign}#{format_decimal(abs_value / 1.0e9, 2)}B"
      abs_value >= 1.0e6 -> "#{sign}#{format_decimal(abs_value / 1.0e6, 2)}M"
      abs_value >= 1.0e3 -> "#{sign}#{format_decimal(abs_value / 1.0e3, 2)}K"
      true -> "#{sign}#{format_decimal(abs_value, 2)}"
    end
  end

  defp format_decimal(%Decimal{} = value, decimals),
    do: value |> Decimal.to_float() |> format_decimal(decimals)

  defp format_decimal(value, decimals) when is_float(value) do
    value
    |> Float.round(decimals)
    |> :erlang.float_to_binary(decimals: decimals)
    |> String.trim_trailing("0")
    |> String.trim_trailing(".")
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} active_tab={:companies}>
      <.header>
        {@company.name}
        <:subtitle>
          <span class="font-mono">{@company.ticker}</span> · CIK {@company.cik}
          <span :if={@company.exchange}>· {@company.exchange}</span>
        </:subtitle>
        <:actions>
          <.link navigate={~p"/companies"} class="btn btn-ghost btn-sm">
            <.icon name="hero-arrow-left" class="size-4" /> Back
          </.link>
          <.button id="sync-button" phx-click="sync" disabled={syncing?(@company)}>
            <.icon name="hero-arrow-path" class={["size-4", syncing?(@company) && "animate-spin"]} />
            {if syncing?(@company), do: "Syncing…", else: "Update data"}
          </.button>
        </:actions>
      </.header>

      <div id="sync-status" class="mb-6 space-y-2">
        <p :if={@syncing_step} class="text-sm text-info">{step_label(@syncing_step)}</p>
        <p :if={@company.sync_state == "error"} class="text-sm text-error">
          Last sync failed: {@company.sync_error}
        </p>
        <p :if={@company.last_synced_at} class="text-sm text-base-content/70">
          Last synced {Calendar.strftime(@company.last_synced_at, "%Y-%m-%d %H:%M")} UTC
        </p>
      </div>

      <div class="space-y-6">
        <section id="profile" class="rounded-box border border-base-200 bg-base-100 p-6">
          <h2 class="text-base font-semibold mb-3">Profile</h2>
          <.list>
            <:item title="SIC">{@company.sic} {@company.sic_description}</:item>
            <:item title="Fiscal year end">{@company.fiscal_year_end}</:item>
            <:item title="State of incorporation">{@company.state_of_incorporation}</:item>
            <:item title="Website">
              <a :if={@company.website} href={@company.website} target="_blank" class="link">
                {@company.website}
              </a>
            </:item>
            <:item title="Status">{@company.status}</:item>
          </.list>
        </section>

        <section id="financials" class="rounded-box border border-base-200 bg-base-100 p-6">
          <h2 class="text-base font-semibold mb-3">Key financials</h2>
          <div :if={@facts == []} class="text-sm text-base-content/70">
            No financial facts yet — run a sync to pull them from SEC.
          </div>
          <div :if={@facts != []} class="overflow-x-auto">
            <table class="table table-sm">
              <thead>
                <tr>
                  <th>Metric</th>
                  <th>Period</th>
                  <th>Value</th>
                </tr>
              </thead>
              <tbody>
                <tr :for={fact <- @facts} id={"fact-#{fact.id}"}>
                  <td>{fact.tag}</td>
                  <td>{fact.fiscal_period} {fact.fiscal_year}</td>
                  <td class="font-mono">{format_fact_value(fact)}</td>
                </tr>
              </tbody>
            </table>
          </div>
        </section>
      </div>

      <section id="filings" class="mt-6 rounded-box border border-base-200 bg-base-100 p-6">
        <div class="flex items-center justify-between mb-3">
          <h2 class="text-base font-semibold">Filings</h2>
          <span id="knowledge-base-count" class="text-sm text-base-content/70">
            {@knowledge_base_document_count} in knowledge base
          </span>
        </div>
        <div :if={@filings == []} class="text-sm text-base-content/70">
          No filings yet — run a sync to pull them from SEC.
        </div>
        <div :if={@filings != []} class="overflow-x-auto">
          <table class="table table-sm">
            <thead>
              <tr>
                <th>Form</th>
                <th>Filed</th>
                <th>Period</th>
                <th>Knowledge base</th>
                <th><span class="sr-only">Document</span></th>
              </tr>
            </thead>
            <tbody>
              <tr :for={filing <- @filings} id={"filing-#{filing.id}"}>
                <td>{filing.form}</td>
                <td>{filing.filing_date}</td>
                <td>{filing.report_date}</td>
                <td>
                  <span
                    :if={MapSet.member?(@ingested_filing_ids, filing.id)}
                    class="badge badge-success badge-sm"
                  >
                    Ingested
                  </span>
                  <span
                    :if={!MapSet.member?(@ingested_filing_ids, filing.id)}
                    class="text-xs text-base-content/40"
                  >
                    —
                  </span>
                </td>
                <td>
                  <a
                    :if={filing.primary_doc_url}
                    href={filing.primary_doc_url}
                    target="_blank"
                    class="link"
                  >
                    View <.icon name="hero-arrow-top-right-on-square" class="size-3" />
                  </a>
                </td>
              </tr>
            </tbody>
          </table>
        </div>
      </section>
    </Layouts.app>
    """
  end
end
