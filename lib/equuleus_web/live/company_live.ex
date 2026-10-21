defmodule EquuleusWeb.CompanyLive do
  use EquuleusWeb, :live_view

  alias Equuleus.Companies
  alias Equuleus.Financials
  alias Equuleus.RAG

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Companies.get_company(id) do
      nil ->
        {:ok,
         socket
         |> put_flash(:error, "That company could not be found.")
         |> push_navigate(to: ~p"/companies")}

      company ->
        if connected?(socket), do: Companies.subscribe_to_sync(company.id)
        {:ok, assign_company_data(socket, company)}
    end
  end

  @impl true
  def handle_event("sync", _params, socket) do
    case Companies.enqueue_sync(socket.assigns.company) do
      {:ok, _job, company} ->
        {:noreply, assign(socket, company: company, syncing_step: :queued)}
    end
  end

  @impl true
  def handle_info({:company_sync, id, message}, %{assigns: %{company: %{id: id}}} = socket) do
    {:noreply, apply_sync_message(socket, message)}
  end

  def handle_info({:company_sync, _other_id, _message}, socket), do: {:noreply, socket}

  def handle_info(_msg, socket), do: {:noreply, socket}

  defp apply_sync_message(socket, {:running, step}) do
    assign(socket, syncing_step: step)
  end

  defp apply_sync_message(socket, {:done, _step}), do: socket

  defp apply_sync_message(socket, :done) do
    case Companies.get_company(socket.assigns.company.id) do
      nil ->
        socket
        |> put_flash(:error, "That company could not be found.")
        |> push_navigate(to: ~p"/companies")

      company ->
        socket
        |> assign_company_data(company)
        |> assign(syncing_step: nil)
        |> put_flash(:info, "Sync complete.")
    end
  end

  defp apply_sync_message(socket, {:error, _reason}) do
    case Companies.get_company(socket.assigns.company.id) do
      nil ->
        socket
        |> put_flash(:error, "That company could not be found.")
        |> push_navigate(to: ~p"/companies")

      company ->
        socket
        |> assign_company_data(company)
        |> assign(syncing_step: nil)
        |> put_flash(:error, "Sync failed. See the error below.")
    end
  end

  defp assign_company_data(socket, company) do
    filings = Companies.list_filings(company.id)
    facts = Financials.list_facts(company.id, limit: :all)

    assign(socket,
      page_title: company.name,
      meta_description: company_meta_description(company),
      company: company,
      facts: Enum.uniq_by(facts, & &1.tag),
      revenue_history: Financials.revenue_history(facts),
      filings: filings,
      ingested_filing_ids: RAG.ingested_filing_ids(Enum.map(filings, & &1.id)),
      knowledge_base_document_count: RAG.filing_document_count(company.id),
      syncing_step: socket.assigns[:syncing_step] || initial_syncing_step(company.sync_state)
    )
  end

  # Opened mid-sync: show a step line until the worker's next broadcast
  # names the actual step.
  defp initial_syncing_step("queued"), do: :queued
  defp initial_syncing_step("running"), do: :running
  defp initial_syncing_step(_sync_state), do: nil

  defp company_meta_description(company) do
    [company.ticker, company.sic_description]
    |> Enum.filter(& &1)
    |> Enum.join(" · ")
    |> case do
      "" -> "#{company.name} on Equuleus."
      details -> "#{company.name} (#{details}) on Equuleus."
    end
  end

  defp syncing?(company), do: company.sync_state in ["queued", "running"]

  defp step_label(:profile), do: "Fetching profile & filings…"
  defp step_label(:facts), do: "Fetching financial facts…"
  defp step_label(:filings), do: "Fetching & embedding filings into the knowledge base…"
  defp step_label(:queued), do: "Queued…"
  defp step_label(:running), do: "Syncing…"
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

  # A small hand-rolled bar chart (no charting dep) for annual Revenues —
  # single series, so no legend (per dataviz guidance): the section title
  # already says what's plotted. Bars use the app's own daisyUI `primary`
  # token rather than a separate hardcoded palette, so it stays theme-aware
  # for free. Only the most recent bar gets a direct value label; the rest
  # read off the gridlines, same "label selectively" rule.
  @chart_view_width 640
  @chart_view_height 232
  @chart_left 56
  @chart_right 16
  # Tall enough that the tallest bar's own value label (drawn above the bar,
  # at the chart's very top when that bar hits the max) has headroom to
  # clear the viewBox instead of clipping against it.
  @chart_top 24
  @chart_bottom 32
  @chart_max_bar_width 24

  defp revenue_chart(assigns) do
    chart_width = @chart_view_width - @chart_left - @chart_right
    chart_height = @chart_view_height - @chart_top - @chart_bottom
    data = assigns.data
    n = length(data)

    max_value =
      case data do
        [] -> 1.0
        _ -> data |> Enum.map(&Decimal.to_float(&1.value)) |> Enum.max() |> max(1.0)
      end

    slot_width = chart_width / n
    bar_width = min(@chart_max_bar_width, slot_width * 0.6)

    bars =
      data
      |> Enum.with_index()
      |> Enum.map(fn {fact, index} ->
        value = Decimal.to_float(fact.value)
        bar_height = chart_height * (value / max_value)
        x = @chart_left + index * slot_width + (slot_width - bar_width) / 2
        y = @chart_top + chart_height - bar_height

        %{
          fiscal_year: fact.fiscal_year,
          path: bar_path(x, y, bar_width, bar_height),
          label_x: x + bar_width / 2,
          label_y: y - 6,
          value_label: format_scaled(fact.value),
          last?: index == n - 1
        }
      end)

    gridlines =
      Enum.map([0.0, 0.5, 1.0], fn frac ->
        %{
          y: @chart_top + chart_height * (1 - frac),
          label: format_scaled(Decimal.from_float(max_value * frac))
        }
      end)

    assigns =
      assigns
      |> assign(:bars, bars)
      |> assign(:gridlines, gridlines)
      |> assign(:x_axis_y, @chart_top + chart_height)
      |> assign(:axis_left, @chart_left)
      |> assign(:axis_right, @chart_left + chart_width)
      |> assign(:view_box, "0 0 #{@chart_view_width} #{@chart_view_height}")

    ~H"""
    <svg viewBox={@view_box} class="w-full h-auto" role="img" aria-label="Revenue by fiscal year">
      <line
        :for={gl <- @gridlines}
        x1={@axis_left}
        y1={gl.y}
        x2={@axis_right}
        y2={gl.y}
        class="stroke-base-content/15"
        stroke-width="1"
      />
      <text
        :for={gl <- @gridlines}
        x={@axis_left - 8}
        y={gl.y + 4}
        text-anchor="end"
        class="fill-base-content/50"
        font-size="10"
      >
        {gl.label}
      </text>
      <path :for={bar <- @bars} d={bar.path} class="fill-primary" />
      <text
        :for={bar <- @bars}
        x={bar.label_x}
        y={@x_axis_y + 16}
        text-anchor="middle"
        class="fill-base-content/60"
        font-size="10"
      >
        {bar.fiscal_year}
      </text>
      <text
        :for={bar <- @bars}
        :if={bar.last?}
        x={bar.label_x}
        y={bar.label_y}
        text-anchor="middle"
        class="fill-base-content font-semibold"
        font-size="10"
      >
        {bar.value_label}
      </text>
    </svg>
    """
  end

  # A rounded-top, square-bottom bar (SVG `rect` only rounds all four
  # corners equally) — per dataviz guidance: bars grow from a flat
  # baseline, so only the data-end should look "capped."
  defp bar_path(x, y, width, height) do
    r = Enum.min([4, width / 2, height])

    "M #{x},#{y + height} " <>
      "L #{x},#{y + r} Q #{x},#{y} #{x + r},#{y} " <>
      "L #{x + width - r},#{y} Q #{x + width},#{y} #{x + width},#{y + r} " <>
      "L #{x + width},#{y + height} Z"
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

      <div id="sync-status" class="mb-5 space-y-1.5">
        <.loading_indicator
          :if={@syncing_step}
          id="company-sync-step"
          label={step_label(@syncing_step)}
        />
        <p :if={@company.sync_state == "error"} class="text-sm text-error">
          Last sync failed: {@company.sync_error}
        </p>
        <p :if={@company.last_synced_at} class="text-sm text-base-content/65">
          Last synced {format_timestamp(@company.last_synced_at)}
        </p>
      </div>

      <div class="space-y-0">
        <.panel id="profile" variant={:quiet} class="pt-1">
          <h2 class="mb-3 text-sm font-semibold uppercase tracking-wide text-base-content/55">
            Profile
          </h2>
          <.list>
            <:item title="SIC">{@company.sic} {@company.sic_description}</:item>
            <:item title="Fiscal year end">{@company.fiscal_year_end}</:item>
            <:item title="State of incorporation">{@company.state_of_incorporation}</:item>
            <:item title="Website">
              <a
                :if={@company.website}
                href={@company.website}
                target="_blank"
                rel="noopener noreferrer"
                class="link"
              >
                {@company.website}
              </a>
            </:item>
            <:item title="Status">{@company.status}</:item>
          </.list>
        </.panel>

        <.panel id="financials" variant={:quiet} class="pt-6">
          <h2 class="mb-3 text-sm font-semibold uppercase tracking-wide text-base-content/55">
            Key financials
          </h2>
          <div :if={@facts == []} class="text-sm text-base-content/65">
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
        </.panel>

        <.panel id="revenue-chart" variant={:quiet} class="pt-6">
          <h2 class="mb-3 text-sm font-semibold uppercase tracking-wide text-base-content/55">
            Revenue trend
          </h2>
          <div :if={@revenue_history == []} class="text-sm text-base-content/65">
            No annual revenue facts yet — run a sync to pull them from SEC.
          </div>
          <.revenue_chart :if={@revenue_history != []} data={@revenue_history} />
        </.panel>

        <.panel id="filings" variant={:quiet} class="pt-6">
          <div class="mb-3 flex items-center justify-between gap-3">
            <h2 class="text-sm font-semibold uppercase tracking-wide text-base-content/55">
              Filings
            </h2>
            <span id="knowledge-base-count" class="text-sm text-base-content/65">
              {@knowledge_base_document_count} in knowledge base
            </span>
          </div>
          <div :if={@filings == []} class="text-sm text-base-content/65">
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
                    <.status_badge
                      :if={MapSet.member?(@ingested_filing_ids, filing.id)}
                      tone={:success}
                      size="sm"
                    >
                      Ingested
                    </.status_badge>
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
                      rel="noopener noreferrer"
                      class="link"
                    >
                      View <.icon name="hero-arrow-top-right-on-square" class="size-3" />
                    </a>
                  </td>
                </tr>
              </tbody>
            </table>
          </div>
        </.panel>
      </div>
    </Layouts.app>
    """
  end
end
