defmodule EquuleusWeb.ChatLive do
  use EquuleusWeb, :live_view

  alias Equuleus.Chat
  alias Equuleus.Chat.Agent
  alias Equuleus.LLM

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> stream_configure(:messages, dom_id: &message_dom_id/1)
     |> stream(:messages, [])
     |> assign(conversation: nil, composer_key: System.unique_integer([:positive]))}
  end

  @impl true
  def handle_params(%{"id" => id}, _uri, socket) do
    id = String.to_integer(id)

    case socket.assigns.conversation do
      %{id: ^id} ->
        # Already loaded (e.g. we just created this conversation and patched
        # to its URL) — avoid resetting the stream and losing in-flight state.
        {:noreply, assign(socket, conversations: Chat.list_conversations())}

      _ ->
        conversation = Chat.get_conversation!(id)

        {:noreply,
         socket
         |> assign(
           conversation: conversation,
           conversations: Chat.list_conversations(),
           streaming: false,
           agent_ref: nil,
           turn_texts: %{},
           page_title: conversation.title || "Chat"
         )
         |> stream(:messages, Chat.list_messages(conversation.id), reset: true)}
    end
  end

  def handle_params(_params, _uri, socket) do
    {:noreply,
     socket
     |> assign(
       conversation: nil,
       conversations: Chat.list_conversations(),
       streaming: false,
       agent_ref: nil,
       turn_texts: %{},
       page_title: "Chat"
     )
     |> stream(:messages, [], reset: true)}
  end

  @impl true
  def handle_event("send_message", %{"text" => text}, socket) do
    text = String.trim(text)

    if text == "" or socket.assigns.streaming do
      {:noreply, socket}
    else
      socket = ensure_conversation(socket, text)
      conversation = socket.assigns.conversation

      {:ok, user_message} = Chat.create_message(conversation.id, %{role: :user, content: text})
      {:ok, agent_ref} = Agent.run(conversation, self())

      {:noreply,
       socket
       |> stream_insert(:messages, user_message)
       |> stream_insert(:messages, streaming_placeholder(0, ""))
       |> assign(
         streaming: true,
         agent_ref: agent_ref,
         turn_texts: %{0 => ""},
         composer_key: System.unique_integer([:positive])
       )}
    end
  end

  def handle_event("change_backend", %{"backend" => backend}, socket) do
    conversation = socket.assigns.conversation

    {:ok, conversation} =
      Chat.update_conversation(conversation, %{
        backend: backend,
        model: LLM.default_model(backend)
      })

    {:noreply, assign(socket, conversation: conversation)}
  end

  def handle_event("delete_conversation", %{"id" => id}, socket) do
    conversation = Chat.get_conversation!(id)
    {:ok, _} = Chat.delete_conversation(conversation)

    socket = assign(socket, conversations: Chat.list_conversations())

    if socket.assigns.conversation && socket.assigns.conversation.id == conversation.id do
      {:noreply, push_patch(socket, to: ~p"/")}
    else
      {:noreply, socket}
    end
  end

  defp ensure_conversation(%{assigns: %{conversation: nil}} = socket, text) do
    {:ok, conversation} = Chat.create_conversation(%{title: title_from_text(text)})

    socket
    |> assign(conversation: conversation, conversations: Chat.list_conversations())
    |> push_patch(to: ~p"/conversations/#{conversation.id}")
  end

  defp ensure_conversation(socket, _text), do: socket

  @title_max_length 60

  defp title_from_text(text) do
    case String.slice(text, 0, @title_max_length) do
      truncated when byte_size(truncated) < byte_size(text) -> truncated <> "…"
      truncated -> truncated
    end
  end

  @impl true
  def handle_info(
        {:agent_turn_delta, ref, iteration, text},
        %{assigns: %{agent_ref: ref}} = socket
      ) do
    key = "turn-#{iteration}"
    updated_text = Map.get(socket.assigns.turn_texts, key, "") <> text

    {:noreply,
     socket
     |> assign(turn_texts: Map.put(socket.assigns.turn_texts, key, updated_text))
     |> stream_insert(:messages, streaming_placeholder(iteration, updated_text))}
  end

  def handle_info({:agent_turn_delta, _ref, _iteration, _text}, socket), do: {:noreply, socket}

  def handle_info(
        {:agent_turn_result, ref, iteration, message, tool_calls},
        %{assigns: %{agent_ref: ref}} = socket
      ) do
    socket =
      socket
      |> stream_delete(:messages, streaming_placeholder(iteration, ""))
      |> stream_insert(:messages, message)

    socket =
      if tool_calls == [] do
        socket
      else
        stream_insert(socket, :messages, tool_call_indicator(iteration, tool_calls))
      end

    {:noreply,
     assign(socket, turn_texts: Map.delete(socket.assigns.turn_texts, "turn-#{iteration}"))}
  end

  def handle_info({:agent_turn_result, _ref, _iteration, _message, _tool_calls}, socket),
    do: {:noreply, socket}

  def handle_info({:agent_done, ref}, %{assigns: %{agent_ref: ref}} = socket) do
    {:noreply,
     assign(socket, streaming: false, agent_ref: nil, conversations: Chat.list_conversations())}
  end

  def handle_info({:agent_done, _ref}, socket), do: {:noreply, socket}

  def handle_info({:agent_error, ref, reason}, %{assigns: %{agent_ref: ref}} = socket) do
    {:noreply,
     socket
     |> assign(streaming: false, agent_ref: nil)
     |> put_flash(:error, "The assistant hit an error: #{inspect(reason)}")}
  end

  def handle_info({:agent_error, _ref, _reason}, socket), do: {:noreply, socket}

  defp message_dom_id(%{id: id}), do: "message-#{id}"

  defp streaming_placeholder(iteration, text) do
    %{id: "turn-#{iteration}", role: :assistant, content: text}
  end

  defp tool_call_indicator(iteration, tool_calls) do
    names = Enum.map_join(tool_calls, ", ", & &1.name)
    %{id: "tool-#{iteration}", role: :tool, content: "Used: #{names}"}
  end

  defp active?(nil, _id), do: false
  defp active?(%{id: current_id}, id), do: current_id == id

  defp render_markdown(nil), do: ""
  defp render_markdown(""), do: ""
  defp render_markdown(text), do: text |> MDEx.to_html!() |> Phoenix.HTML.raw()

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} active_tab={:chat}>
      <div class="flex gap-4 h-[calc(100vh-8rem)]">
        <aside class="w-64 shrink-0 rounded-box border border-base-200 bg-base-100 p-3 overflow-y-auto">
          <.link
            patch={~p"/"}
            id="new-conversation"
            class="btn btn-primary btn-sm w-full mb-3"
          >
            <.icon name="hero-plus" class="size-4" /> New chat
          </.link>

          <ul id="conversations" class="space-y-1">
            <li :for={conversation <- @conversations} id={"conversation-#{conversation.id}"}>
              <div class={[
                "group flex items-center gap-1 rounded-btn px-2 py-1.5 text-sm",
                active?(@conversation, conversation.id) && "bg-base-200 font-medium"
              ]}>
                <.link patch={~p"/conversations/#{conversation.id}"} class="flex-1 truncate">
                  {conversation.title || "New conversation"}
                </.link>
                <button
                  type="button"
                  phx-click="delete_conversation"
                  phx-value-id={conversation.id}
                  data-confirm="Delete this conversation?"
                  class="opacity-0 group-hover:opacity-100 text-base-content/50 hover:text-error"
                >
                  <.icon name="hero-trash" class="size-3.5" />
                </button>
              </div>
            </li>
          </ul>
        </aside>

        <div class="flex-1 flex flex-col rounded-box border border-base-200 bg-base-100 p-4 min-w-0">
          <div :if={@conversation} class="flex items-center justify-between mb-3">
            <h1 class="text-base font-semibold truncate">{@conversation.title}</h1>
            <.form
              for={to_form(%{})}
              id="backend-form"
              phx-change="change_backend"
              class="flex items-center gap-2"
            >
              <select id="backend-picker" name="backend" class="select select-sm">
                <option
                  :for={name <- LLM.backend_names()}
                  value={name}
                  selected={name == @conversation.backend}
                >
                  {name}
                </option>
              </select>
            </.form>
          </div>

          <div id="messages" phx-update="stream" class="flex-1 overflow-y-auto space-y-3 pr-1">
            <div
              id="messages-empty"
              class="hidden only:flex h-full items-center justify-center text-center text-sm text-base-content/60"
            >
              Ask about a tracked company's financials or filings to get started.
            </div>
            <div
              :for={{dom_id, message} <- @streams.messages}
              id={dom_id}
              class={[
                "rounded-box px-4 py-2 max-w-3xl text-sm leading-relaxed prose prose-sm",
                message.role == :user && "bg-primary/10 ml-auto",
                message.role == :assistant && "bg-base-200",
                message.role == :tool &&
                  "bg-base-200/50 text-xs italic text-base-content/60 max-w-none"
              ]}
            >
              {render_markdown(message.content)}
            </div>
          </div>

          <.form
            for={to_form(%{})}
            id={"composer-#{@composer_key}"}
            phx-submit="send_message"
            class="mt-3 flex gap-2"
          >
            <.input
              type="textarea"
              name="text"
              id={"composer-input-#{@composer_key}"}
              value=""
              rows="2"
              class="w-full textarea"
              placeholder="Ask about a tracked company's financials or filings…"
              disabled={@streaming}
            />
            <.button disabled={@streaming}>
              <.icon name="hero-paper-airplane" class="size-4" />
            </.button>
          </.form>

          <p class="mt-2 text-xs text-base-content/50">
            Equuleus provides analysis and information grounded in your local knowledge base, not
            investment advice.
          </p>
        </div>
      </div>
    </Layouts.app>
    """
  end
end
