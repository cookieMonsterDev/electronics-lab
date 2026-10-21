defmodule EquuleusWeb.CompaniesLive do
  use EquuleusWeb, :live_view

  alias Equuleus.Companies

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(
       page_title: "Companies",
       show_add_modal: false,
       ticker_query: "",
       ticker_results: [],
       subscribed_company_ids: MapSet.new()
     )}
  end

  @impl true
  def handle_params(params, _url, socket) do
    search = params["search"] || ""
    sort_by = parse_sort_by(params["sort_by"])
    sort_dir = parse_sort_dir(params["sort_dir"])
    status = params["status"]

    companies =
      Companies.list_companies(
        search: search,
        sort_by: sort_by,
        sort_dir: sort_dir,
        status: status
      )

    new_ids = MapSet.new(Enum.map(companies, & &1.id))

    if connected?(socket) do
      sync_subscriptions(socket.assigns.subscribed_company_ids, new_ids)
    end

    {:noreply,
     socket
     |> assign(
       search: search,
       sort_by: sort_by,
       sort_dir: sort_dir,
       status: status,
       companies_count: length(companies),
       subscribed_company_ids: new_ids
     )
     |> stream(:companies, companies, reset: true)}
  end

  defp sync_subscriptions(old_ids, new_ids) do
    Enum.each(MapSet.difference(old_ids, new_ids), &Companies.unsubscribe_from_sync/1)
    Enum.each(MapSet.difference(new_ids, old_ids), &Companies.subscribe_to_sync/1)
  end

  @impl true
  def handle_event("search", %{"value" => term}, socket) do
    {:noreply, push_patch(socket, to: build_path(socket, search: term))}
  end

  def handle_event("toggle_sort", %{"field" => field}, socket) do
    new_sort_by = parse_sort_by(field)

    new_sort_dir =
      if new_sort_by == socket.assigns.sort_by and socket.assigns.sort_dir == :asc,
        do: :desc,
        else: :asc

    {:noreply, push_patch(socket, to: build_path(socket, sort_by: field, sort_dir: new_sort_dir))}
  end

  def handle_event("filter_status", %{"status" => status}, socket) do
    {:noreply, push_patch(socket, to: build_path(socket, status: status))}
  end

  def handle_event("update_all", _params, socket) do
    # Always enqueue active companies only — archived rows stay frozen even
    # when the current filter shows "All".
    active = Companies.list_companies(status: "active")
    :ok = Companies.enqueue_sync_all(active)

    # One re-query for refreshed sync_state; only stream_insert rows that
    # match the current filter (e.g. Archived view must not gain active rows).
    refreshed = Companies.list_companies(status: "active")

    socket =
      Enum.reduce(refreshed, socket, fn company, acc ->
        if visible_in_current_filter?(company, socket.assigns) do
          stream_insert(acc, :companies, company)
        else
          acc
        end
      end)

    flash =
      case length(active) do
        0 -> "No active companies to update."
        1 -> "Queued 1 company for update."
        n -> "Queued #{n} companies for update."
      end

    {:noreply, put_flash(socket, :info, flash)}
  end

  def handle_event("open_add_modal", _params, socket) do
    {:noreply, assign(socket, show_add_modal: true, ticker_query: "", ticker_results: [])}
  end

  def handle_event("close_add_modal", _params, socket) do
    {:noreply, assign(socket, show_add_modal: false)}
  end

  def handle_event("ticker_search", %{"value" => query}, socket) do
    results = if String.trim(query) == "", do: [], else: Companies.search_tickers(query, limit: 8)
    socket = assign(socket, ticker_query: query, ticker_results: results)

    socket =
      if results == [] and String.trim(query) != "" and not Companies.ticker_directory_ready?() do
        put_flash(
          socket,
          :error,
          "The ticker directory couldn't be loaded. Check your data-source contact settings (e.g. EDGAR user agent in Settings) and try again."
        )
      else
        socket
      end

    {:noreply, socket}
  end

  def handle_event("select_ticker", %{"cik" => cik, "ticker" => ticker, "name" => name}, socket) do
    case Companies.create_company(%{cik: cik, ticker: ticker, name: name}) do
      {:ok, company} ->
        if connected?(socket), do: Companies.subscribe_to_sync(company.id)

        {:noreply,
         socket
         |> assign(
           show_add_modal: false,
           companies_count: socket.assigns.companies_count + 1,
           subscribed_company_ids: MapSet.put(socket.assigns.subscribed_company_ids, company.id)
         )
         |> stream_insert(:companies, company, at: 0)
         |> put_flash(:info, "Added #{company.name} (#{company.ticker}).")}

      {:error, changeset} ->
        {:noreply, put_flash(socket, :error, "Couldn't add company: #{error_summary(changeset)}")}
    end
  end

  def handle_event("archive", %{"id" => id}, socket) do
    case Companies.get_company(id) do
      nil ->
        {:noreply, put_flash(socket, :error, "That company no longer exists.")}

      company ->
        case Companies.archive_company(company) do
          {:ok, archived} ->
            {:noreply, refresh_row(socket, archived)}

          {:error, changeset} ->
            {:noreply,
             put_flash(socket, :error, "Couldn't archive company: #{error_summary(changeset)}")}
        end
    end
  end

  def handle_event("unarchive", %{"id" => id}, socket) do
    case Companies.get_company(id) do
      nil ->
        {:noreply, put_flash(socket, :error, "That company no longer exists.")}

      company ->
        case Companies.unarchive_company(company) do
          {:ok, active} ->
            {:noreply, refresh_row(socket, active)}

          {:error, changeset} ->
            {:noreply,
             put_flash(socket, :error, "Couldn't unarchive company: #{error_summary(changeset)}")}
        end
    end
  end

  def handle_event("delete", %{"id" => id}, socket) do
    case Companies.get_company(id) do
      nil ->
        {:noreply, put_flash(socket, :error, "That company no longer exists.")}

      company ->
        case Companies.delete_company(company) do
          {:ok, _} ->
            {:noreply,
             socket
             |> assign(companies_count: socket.assigns.companies_count - 1)
             |> stream_delete(:companies, company)}

          {:error, changeset} ->
            {:noreply,
             put_flash(socket, :error, "Couldn't delete company: #{error_summary(changeset)}")}
        end
    end
  end

  @impl true
  def handle_info({:company_sync, company_id, _message}, socket) do
    if MapSet.member?(socket.assigns.subscribed_company_ids, company_id) do
      case Companies.get_company(company_id) do
        # The company was deleted from another tab/session between the
        # sync broadcast firing and this handler running — nothing to
        # refresh in the stream.
        nil -> {:noreply, socket}
        company -> {:noreply, stream_insert(socket, :companies, company)}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_info(_msg, socket), do: {:noreply, socket}

  # A status change can move a row out of the active filter (e.g. archiving
  # while viewing "Active"), so drop it from the stream instead of updating it.
  defp refresh_row(socket, company) do
    if visible_in_current_filter?(company, socket.assigns) do
      stream_insert(socket, :companies, company)
    else
      Companies.unsubscribe_from_sync(company.id)

      socket
      |> assign(
        companies_count: socket.assigns.companies_count - 1,
        subscribed_company_ids: MapSet.delete(socket.assigns.subscribed_company_ids, company.id)
      )
      |> stream_delete(:companies, company)
    end
  end

  defp visible_in_current_filter?(company, assigns) do
    status_ok? =
      case assigns.status do
        nil -> true
        "" -> true
        status -> company.status == status
      end

    search = assigns.search || ""

    search_ok? =
      search == "" or
        String.contains?(String.downcase(company.name || ""), String.downcase(search)) or
        String.contains?(String.downcase(company.ticker || ""), String.downcase(search)) or
        String.contains?(company.cik || "", search)

    status_ok? and search_ok?
  end

  defp build_path(socket, overrides) do
    params =
      %{
        search: socket.assigns.search,
        sort_by: socket.assigns.sort_by,
        sort_dir: socket.assigns.sort_dir,
        status: socket.assigns.status
      }
      |> Map.merge(Map.new(overrides))
      |> Enum.reject(fn {_k, v} -> v in [nil, ""] end)

    ~p"/companies?#{params}"
  end

  defp parse_sort_by("ticker"), do: :ticker
  defp parse_sort_by("cik"), do: :cik
  defp parse_sort_by("exchange"), do: :exchange
  defp parse_sort_by("last_synced_at"), do: :last_synced_at
  defp parse_sort_by("status"), do: :status
  defp parse_sort_by(_other), do: :name

  defp parse_sort_dir(value), do: EquuleusWeb.LiveHelpers.parse_sort_dir(value, :asc)

  defp company_status_tone("active"), do: :success
  defp company_status_tone("archived"), do: :ghost
  defp company_status_tone(_), do: :ghost

  defp company_sync_tone("idle"), do: :ghost
  defp company_sync_tone("queued"), do: :info
  defp company_sync_tone("running"), do: :warning
  defp company_sync_tone("error"), do: :error
  defp company_sync_tone(_), do: :ghost

  defp company_sync_label("running"), do: "syncing"
  defp company_sync_label(state) when is_binary(state), do: state
  defp company_sync_label(_), do: "idle"

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} active_tab={:companies}>
      <.header>
        Companies
        <:subtitle>Track companies and sync their filings into the knowledge base.</:subtitle>
        <:actions>
          <.button
            id="update-data-button"
            phx-click="update_all"
            disabled={@companies_count == 0}
          >
            <.icon name="hero-arrow-path" class="size-4" /> Update data
          </.button>
          <.button id="add-company-button" variant="primary" phx-click="open_add_modal">
            <.icon name="hero-plus" class="size-4" /> Add company
          </.button>
        </:actions>
      </.header>

      <div class="mb-3 flex flex-wrap items-center gap-3">
        <input
          id="company-search"
          type="search"
          value={@search}
          placeholder="Search by name, ticker, or CIK…"
          aria-label="Search companies"
          class="input input-bordered input-sm w-full max-w-xs"
          phx-keyup="search"
          phx-debounce="300"
        />
        <div class="join" role="group" aria-label="Filter by status">
          <button
            id="filter-status-all"
            class={["btn btn-sm join-item", is_nil(@status) && "btn-active"]}
            phx-click="filter_status"
            phx-value-status=""
          >
            All
          </button>
          <button
            id="filter-status-active"
            class={["btn btn-sm join-item", @status == "active" && "btn-active"]}
            phx-click="filter_status"
            phx-value-status="active"
          >
            Active
          </button>
          <button
            id="filter-status-archived"
            class={["btn btn-sm join-item", @status == "archived" && "btn-active"]}
            phx-click="filter_status"
            phx-value-status="archived"
          >
            Archived
          </button>
        </div>
      </div>

      <.empty_state :if={@companies_count == 0} id="companies-empty">
        No companies yet. Add one to start building the knowledge base.
      </.empty_state>

      <div :if={@companies_count > 0} class="overflow-x-auto">
        <table class="table table-sm table-zebra">
          <thead>
            <tr>
              <.sortable_th
                :for={
                  {field, label} <- [
                    {:ticker, "Ticker"},
                    {:name, "Name"},
                    {:exchange, "Exchange"},
                    {:status, "Status"},
                    {:last_synced_at, "Last synced"}
                  ]
                }
                field={field}
                label={label}
                sort_by={@sort_by}
                sort_dir={@sort_dir}
              />
              <th><span class="sr-only">Actions</span></th>
            </tr>
          </thead>
          <tbody id="companies" phx-update="stream">
            <tr :for={{dom_id, company} <- @streams.companies} id={dom_id}>
              <td class="font-mono">
                <.link navigate={~p"/companies/#{company.id}"} class="link">{company.ticker}</.link>
              </td>
              <td>
                <.link navigate={~p"/companies/#{company.id}"} class="link link-hover">{company.name}</.link>
              </td>
              <td>{company.exchange}</td>
              <td>
                <.status_badge tone={company_status_tone(company.status)}>
                  {company.status}
                </.status_badge>
                <.status_badge
                  id={"company-#{company.id}-sync"}
                  tone={company_sync_tone(company.sync_state)}
                >
                  {company_sync_label(company.sync_state)}
                </.status_badge>
              </td>
              <td>
                {format_timestamp(company.last_synced_at)}
              </td>
              <td class="whitespace-nowrap">
                <button
                  :if={company.status == "active"}
                  class="btn btn-ghost btn-sm"
                  phx-click="archive"
                  phx-value-id={company.id}
                >
                  Archive
                </button>
                <button
                  :if={company.status == "archived"}
                  class="btn btn-ghost btn-sm"
                  phx-click="unarchive"
                  phx-value-id={company.id}
                >
                  Unarchive
                </button>
                <button
                  class="btn btn-ghost btn-sm text-error"
                  phx-click="delete"
                  phx-value-id={company.id}
                  data-confirm={"Permanently delete #{company.name}? This removes all its ingested data."}
                >
                  Delete
                </button>
              </td>
            </tr>
          </tbody>
        </table>
      </div>

      <.modal
        id="add-company-modal"
        open={@show_add_modal}
        on_cancel={JS.push("close_add_modal")}
        initial_focus="#add-company-search"
      >
        <:title>Add company</:title>
        <p class="mt-1 text-sm text-base-content/70">
          Search the ticker directory by ticker or company name.
        </p>

        <label for="add-company-search" class="sr-only">Ticker or company name</label>
        <input
          id="add-company-search"
          type="text"
          value={@ticker_query}
          placeholder="e.g. NVDA or NVIDIA"
          class="input input-bordered mt-4 w-full"
          phx-keyup="ticker_search"
          phx-debounce="200"
          name="value"
          autocomplete="off"
        />

        <ul id="ticker-results" class="mt-3 max-h-64 overflow-y-auto">
          <li :for={result <- @ticker_results} id={"ticker-result-#{result.cik}"}>
            <button
              type="button"
              class="flex w-full cursor-pointer items-center justify-between gap-3 rounded-box p-2 text-left hover:bg-base-200 focus-visible:bg-base-200 focus-visible:outline-none"
              phx-click="select_ticker"
              phx-value-cik={result.cik}
              phx-value-ticker={result.ticker}
              phx-value-name={result.name}
            >
              <span class="font-mono text-sm">{result.ticker}</span>
              <span class="flex-1 truncate text-sm">{result.name}</span>
            </button>
          </li>
        </ul>
        <.empty_state
          :if={@ticker_results == [] and String.trim(@ticker_query) != ""}
          id="ticker-results-empty"
          class="mt-3 py-6"
        >
          No matching tickers.
        </.empty_state>

        <:actions>
          <button
            id="close-add-company-modal"
            type="button"
            class="btn btn-sm"
            phx-click="close_add_modal"
          >
            Cancel
          </button>
        </:actions>
      </.modal>
    </Layouts.app>
    """
  end
end
