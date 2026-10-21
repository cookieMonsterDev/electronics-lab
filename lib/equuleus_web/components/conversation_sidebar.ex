defmodule EquuleusWeb.Components.ConversationSidebar do
  @moduledoc """
  Persistent chat-thread list for the app sidebar (search, open, delete).

  Rendered from `Layouts.app` on every main page so threads stay reachable
  outside ChatLive. ChatLive refreshes the list via `send_update/2` when
  conversations are created or reordered.
  """

  use EquuleusWeb, :live_component

  alias Equuleus.Chat

  @impl true
  def update(%{refresh: _} = assigns, socket) do
    {:ok,
     socket
     |> assign(Map.take(assigns, [:id, :active_conversation_id, :use_patch]))
     |> assign_filtered()}
  end

  def update(assigns, socket) do
    socket =
      socket
      |> assign(assigns)
      |> assign_new(:query, fn -> "" end)
      |> assign_new(:active_conversation_id, fn -> nil end)
      |> assign_new(:use_patch, fn -> false end)

    socket =
      if Map.has_key?(socket.assigns, :conversations) do
        socket
      else
        assign_filtered(socket)
      end

    {:ok, socket}
  end

  @impl true
  def handle_event("filter_conversations", %{"q" => q}, socket) do
    {:noreply,
     socket
     |> assign(:query, q)
     |> assign_filtered()}
  end

  def handle_event("delete_conversation", %{"id" => id}, socket) do
    case Chat.get_conversation(id) do
      nil ->
        # LiveComponent flash is applied on the parent LiveView process.
        send(self(), {:conversation_sidebar_flash, :error, "That conversation no longer exists."})
        {:noreply, assign_filtered(socket)}

      conversation ->
        {:ok, _} = Chat.delete_conversation(conversation)
        socket = assign_filtered(socket)

        if socket.assigns.active_conversation_id == conversation.id do
          # ChatLive uses patch so the LiveView process (and in-flight agent
          # reattach) is preserved; other pages never pass an active id.
          {:noreply, push_patch(socket, to: ~p"/")}
        else
          {:noreply, socket}
        end
    end
  end

  defp assign_filtered(socket) do
    conversations =
      Chat.list_conversations()
      |> filter_conversations(socket.assigns[:query] || "")

    assign(socket, :conversations, conversations)
  end

  defp filter_conversations(conversations, query) when query in [nil, ""], do: conversations

  defp filter_conversations(conversations, query) do
    needle = String.downcase(String.trim(query))

    Enum.filter(conversations, fn conversation ->
      String.contains?(String.downcase(conversation_title(conversation)), needle)
    end)
  end

  defp conversation_title(conversation), do: conversation.title || "New conversation"

  @impl true
  def render(assigns) do
    ~H"""
    <div id={@id} class="flex min-h-0 flex-1 flex-col">
      <form
        id="conversation-search"
        phx-change="filter_conversations"
        phx-submit="filter_conversations"
        phx-target={@myself}
        class="mb-2 border-b border-base-300"
        role="search"
      >
        <label class="flex h-10 w-full items-center gap-2 px-2">
          <.icon name="lucide-search" class="size-4 shrink-0 text-base-content/50" />
          <input
            type="search"
            name="q"
            value={@query}
            placeholder="Search your threads…"
            autocomplete="off"
            phx-debounce="200"
            class="min-w-0 flex-1 bg-transparent text-sm text-base-content placeholder:text-base-content/45 focus:outline-none"
            aria-label="Search conversations"
          />
        </label>
      </form>

      <ul
        id="conversations"
        class="min-h-0 flex-1 space-y-0.5 overflow-y-auto"
        aria-label="Conversations"
      >
        <li :for={conversation <- @conversations} id={"conversation-#{conversation.id}"}>
          <.list_nav_item
            patch={if(@use_patch, do: ~p"/conversations/#{conversation.id}")}
            navigate={unless(@use_patch, do: ~p"/conversations/#{conversation.id}")}
            active={@active_conversation_id == conversation.id}
          >
            {conversation_title(conversation)}
            <:actions>
              <button
                type="button"
                phx-click="delete_conversation"
                phx-value-id={conversation.id}
                phx-target={@myself}
                data-confirm={"Delete “#{conversation_title(conversation)}”? This can't be undone."}
                class="rounded p-1 text-base-content/40 opacity-0 transition-opacity hover:text-error group-hover:opacity-100 focus-visible:opacity-100 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-primary/40 [@media(hover:none)]:opacity-100"
                aria-label={"Delete conversation “#{conversation_title(conversation)}”"}
              >
                <.icon name="hero-trash" class="size-3.5" />
              </button>
            </:actions>
          </.list_nav_item>
        </li>
        <li :if={@conversations == []} id="conversations-empty">
          <.empty_state class="px-3 py-6">
            {if String.trim(@query) == "",
              do: "No conversations yet.",
              else: "No conversations match your search."}
          </.empty_state>
        </li>
      </ul>
    </div>
    """
  end
end
