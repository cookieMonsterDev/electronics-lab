defmodule EquuleusWeb.ChatLive do
  use EquuleusWeb, :live_view

  @impl true
  def mount(_params, _session, socket) do
    {:ok, assign(socket, page_title: "Chat")}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} active_tab={:chat}>
      <div
        id="chat-placeholder"
        class="rounded-box border border-base-200 bg-base-100 p-8 text-center"
      >
        <h1 class="text-lg font-semibold">Chat</h1>
        <p class="mt-2 text-sm text-base-content/70">
          The financial assistant chat is coming soon.
        </p>
      </div>
    </Layouts.app>
    """
  end
end
