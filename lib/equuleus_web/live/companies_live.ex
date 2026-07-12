defmodule EquuleusWeb.CompaniesLive do
  use EquuleusWeb, :live_view

  @impl true
  def mount(_params, _session, socket) do
    {:ok, assign(socket, page_title: "Companies")}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} active_tab={:companies}>
      <div
        id="companies-placeholder"
        class="rounded-box border border-base-200 bg-base-100 p-8 text-center"
      >
        <h1 class="text-lg font-semibold">Companies</h1>
        <p class="mt-2 text-sm text-base-content/70">
          Track companies and sync their filings soon.
        </p>
      </div>
    </Layouts.app>
    """
  end
end
