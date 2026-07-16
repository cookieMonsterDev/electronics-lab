defmodule EquuleusWeb.ChatLive do
  use EquuleusWeb, :live_view

  require Logger

  alias Equuleus.Chat
  alias Equuleus.Chat.Agent
  alias Equuleus.LLM
  alias Equuleus.LLM.Pricing
  alias Equuleus.Materials.TextExtractor
  alias Equuleus.RAG

  @attachment_extensions ~w(.pdf .epub .txt .md)

  # Render raw HTML from LLM/filing markdown, then sanitize (ammonia defaults)
  # before `Phoenix.HTML.raw/1`. `unsafe: true` is required so MDEx emits HTML
  # that the sanitizer can clean; without it raw tags are omitted entirely.
  @mdex_options [
    render: [unsafe: true],
    sanitize: MDEx.Document.default_sanitize_options()
  ]

  @impl true
  def mount(_params, _session, socket) do
    prompt_presets = Chat.list_prompt_presets()

    {:ok,
     socket
     |> stream_configure(:messages, dom_id: &message_dom_id/1)
     |> stream_configure(:conversations, dom_id: &"conversation-#{&1.id}")
     |> stream(:messages, [])
     |> stream(:conversations, [])
     |> assign(
       conversation: nil,
       composer_key: System.unique_integer([:positive]),
       prompt_presets: prompt_presets,
       selected_prompt_preset_id: default_prompt_preset_id(prompt_presets),
       streaming: false,
       agent_ref: nil,
       agent_task_pid: nil,
       agent_subscription_id: nil,
       turn_texts: %{},
       token_usage: token_usage([]),
       citations: %{}
     )
     |> allow_upload(:attachment,
       accept: @attachment_extensions,
       max_entries: 5,
       max_file_size: 20_000_000
     )}
  end

  @impl true
  def terminate(_reason, socket) do
    # Leave in-flight agents running — Chat → Companies → Chat remounts this
    # LiveView and must be able to reattach via PubSub + RunTracker.
    unsubscribe_agent(socket)
    :ok
  end

  defp default_prompt_preset_id(prompt_presets) do
    case Enum.find(prompt_presets, & &1.is_default) do
      nil -> nil
      preset -> preset.id
    end
  end

  @impl true
  def handle_params(%{"id" => id}, _uri, socket) do
    case Integer.parse(id) do
      {id, ""} -> load_conversation(socket, id)
      _ -> conversation_not_found(socket)
    end
  end

  def handle_params(_params, _uri, socket) do
    Chat.clear_remembered_conversation()
    socket = unsubscribe_agent(socket)

    {:noreply,
     socket
     |> assign(
       conversation: nil,
       streaming: false,
       agent_ref: nil,
       agent_task_pid: nil,
       turn_texts: %{},
       token_usage: token_usage([]),
       citations: %{},
       page_title: "Chat"
     )
     |> assign_chat_nav_path()
     |> stream(:conversations, Chat.list_conversations(), reset: true)
     |> stream(:messages, [], reset: true)}
  end

  defp load_conversation(%{assigns: %{conversation: %{id: id}, streaming: true}} = socket, id) do
    # Already loaded with an in-flight run (e.g. we just created this
    # conversation and patched to its URL) — avoid resetting the stream.
    Chat.remember_conversation(id)

    {:noreply,
     socket
     |> stream(:conversations, Chat.list_conversations(), reset: true)
     |> assign_chat_nav_path()}
  end

  defp load_conversation(%{assigns: %{conversation: %{id: id}}} = socket, id) do
    Chat.remember_conversation(id)

    {:noreply,
     socket
     |> maybe_attach_active_run()
     |> stream(:conversations, Chat.list_conversations(), reset: true)
     |> assign_chat_nav_path()}
  end

  defp load_conversation(socket, id) do
    case Chat.get_conversation(id) do
      nil ->
        conversation_not_found(socket)

      conversation ->
        messages = Chat.list_messages(conversation.id)
        citations = Chat.collect_citations(messages)
        Chat.remember_conversation(conversation.id)

        {:noreply,
         socket
         |> assign(
           conversation: conversation,
           token_usage: token_usage(messages),
           citations: citations,
           page_title: conversation.title || "Chat"
         )
         |> subscribe_agent(conversation.id)
         |> stream(:conversations, Chat.list_conversations(), reset: true)
         |> stream(:messages, decorate_messages(visible_messages(messages), citations),
           reset: true
         )
         |> attach_active_run()
         |> assign_chat_nav_path()}
    end
  end

  defp conversation_not_found(socket) do
    Chat.clear_remembered_conversation()
    socket = unsubscribe_agent(socket)

    {:noreply,
     socket
     |> put_flash(:error, "That conversation could not be found.")
     |> push_navigate(to: ~p"/")}
  end

  defp assign_chat_nav_path(socket) do
    path =
      case Chat.remembered_conversation_id() do
        nil -> ~p"/"
        id -> ~p"/conversations/#{id}"
      end

    assign(socket, :chat_nav_path, path)
  end

  defp subscribe_agent(socket, conversation_id) do
    if connected?(socket) do
      case socket.assigns.agent_subscription_id do
        ^conversation_id ->
          socket

        old_id ->
          if old_id, do: Chat.unsubscribe_agent(old_id)
          :ok = Chat.subscribe_agent(conversation_id)
          assign(socket, agent_subscription_id: conversation_id)
      end
    else
      socket
    end
  end

  defp unsubscribe_agent(socket) do
    case socket.assigns[:agent_subscription_id] do
      nil ->
        socket

      conversation_id ->
        Chat.unsubscribe_agent(conversation_id)
        assign(socket, agent_subscription_id: nil)
    end
  end

  defp maybe_attach_active_run(%{assigns: %{streaming: true}} = socket), do: socket
  defp maybe_attach_active_run(socket), do: attach_active_run(socket)

  defp attach_active_run(%{assigns: %{conversation: nil}} = socket) do
    assign(socket, streaming: false, agent_ref: nil, agent_task_pid: nil, turn_texts: %{})
  end

  defp attach_active_run(socket) do
    case Chat.active_agent_run(socket.assigns.conversation.id) do
      nil ->
        assign(socket, streaming: false, agent_ref: nil, agent_task_pid: nil, turn_texts: %{})

      run ->
        socket
        |> assign(
          streaming: true,
          agent_ref: run.ref,
          agent_task_pid: run.task_pid,
          turn_texts: run.turn_texts
        )
        |> restore_streaming_ui(run)
    end
  end

  defp restore_streaming_ui(socket, run) do
    socket =
      Enum.reduce(run.tool_indicators, socket, fn {iteration, tool_calls}, sock ->
        stream_insert(sock, :messages, tool_call_indicator(iteration, tool_calls))
      end)

    socket =
      Enum.reduce(run.turn_texts, socket, fn {"turn-" <> iter, text}, sock ->
        case Integer.parse(iter) do
          {iteration, ""} -> stream_insert(sock, :messages, streaming_placeholder(iteration, text))
          _ -> sock
        end
      end)

    pending = run.pending_iteration
    pending_key = "turn-#{pending}"

    if Map.has_key?(run.turn_texts, pending_key) do
      socket
    else
      stream_insert(socket, :messages, streaming_placeholder(pending, ""))
    end
  end

  @impl true
  def handle_event("send_message", %{"text" => text}, socket) do
    text = String.trim(text)
    filenames = Enum.map(socket.assigns.uploads.attachment.entries, & &1.client_name)

    if (text == "" and filenames == []) or socket.assigns.streaming do
      {:noreply, socket}
    else
      socket = ensure_conversation(socket, title_source(text, filenames))
      conversation = socket.assigns.conversation
      content = append_attachment_note(text, filenames)

      {:ok, user_message} =
        Chat.create_message(conversation.id, %{role: :user, content: content})

      socket = ingest_attachments(socket, user_message)
      socket = subscribe_agent(socket, conversation.id)

      {:ok, agent_ref, agent_task_pid} = Agent.run(conversation)

      {:noreply,
       socket
       |> stream_insert(:messages, decorate_message(user_message, socket.assigns.citations))
       |> stream_insert(:messages, streaming_placeholder(0, ""))
       |> assign(
         streaming: true,
         agent_ref: agent_ref,
         agent_task_pid: agent_task_pid,
         turn_texts: %{"turn-0" => ""},
         composer_key: System.unique_integer([:positive])
       )}
    end
  end

  def handle_event("stop_generation", _params, socket) do
    if socket.assigns.streaming do
      socket = cancel_agent_task(socket)

      {:noreply,
       socket
       |> clear_streaming_placeholders()
       |> assign(streaming: false, agent_ref: nil, agent_task_pid: nil, turn_texts: %{})}
    else
      {:noreply, socket}
    end
  end

  def handle_event("validate", _params, socket), do: {:noreply, socket}

  def handle_event("select_prompt_preset", %{"prompt_preset_id" => id}, socket) do
    # The picker only ever renders `@prompt_presets` ids as option values,
    # but the value is attacker-controlled input as far as the server is
    # concerned — parse defensively instead of assuming it's an integer.
    case Integer.parse(id) do
      {parsed_id, ""} -> {:noreply, assign(socket, selected_prompt_preset_id: parsed_id)}
      _ -> {:noreply, socket}
    end
  end

  def handle_event("cancel_upload", %{"ref" => ref}, socket) do
    {:noreply, cancel_upload(socket, :attachment, ref)}
  end

  def handle_event("change_backend", %{"backend" => backend}, socket) do
    # The picker only ever renders `LLM.backend_names()` as options, but
    # `phx-value`s are attacker-controlled input as far as the server is
    # concerned — an unrecognized name would otherwise make
    # `LLM.default_model/1` return `nil` and blow up the changeset match.
    if backend in LLM.backend_names() do
      conversation = socket.assigns.conversation

      {:ok, conversation} =
        Chat.update_conversation(conversation, %{
          backend: backend,
          model: LLM.default_model(backend)
        })

      {:noreply, assign(socket, conversation: conversation)}
    else
      {:noreply, put_flash(socket, :error, "Unknown backend: #{backend}")}
    end
  end

  def handle_event("delete_conversation", %{"id" => id}, socket) do
    case Chat.get_conversation(id) do
      nil ->
        {:noreply, put_flash(socket, :error, "That conversation no longer exists.")}

      conversation ->
        {:ok, _} = Chat.delete_conversation(conversation)

        socket = stream_delete(socket, :conversations, conversation)

        if socket.assigns.conversation && socket.assigns.conversation.id == conversation.id do
          {:noreply, push_patch(socket, to: ~p"/")}
        else
          {:noreply, socket}
        end
    end
  end

  defp cancel_agent_task(socket) do
    case socket.assigns.conversation do
      %{id: conversation_id} ->
        _ = Chat.cancel_agent_run(conversation_id)
        assign(socket, agent_task_pid: nil, agent_ref: nil)

      _ ->
        case socket.assigns[:agent_task_pid] do
          pid when is_pid(pid) ->
            _ = Task.Supervisor.terminate_child(Equuleus.TaskSupervisor, pid)
            assign(socket, agent_task_pid: nil, agent_ref: nil)

          _ ->
            socket
        end
    end
  end

  defp ensure_conversation(%{assigns: %{conversation: nil}} = socket, title_source) do
    attrs =
      %{title: title_from_text(title_source)}
      |> Map.merge(prompt_preset_override_attrs(socket))

    {:ok, conversation} = Chat.create_conversation(attrs)

    socket
    |> assign(conversation: conversation)
    |> stream_insert(:conversations, conversation, at: 0)
    |> push_patch(to: ~p"/conversations/#{conversation.id}")
  end

  defp ensure_conversation(socket, _title_source), do: socket

  # Only sets `system_prompt_override` when the picker was moved off the
  # default preset — leaving it nil for the default (or an untouched
  # picker) means `Chat.Agent`'s own precedence (override > default preset
  # > hardcoded fallback) already lands on the same content, so the common
  # case behaves exactly as it did before presets existed.
  defp prompt_preset_override_attrs(socket) do
    selected_id = socket.assigns.selected_prompt_preset_id

    socket.assigns.prompt_presets
    |> Enum.find(&(&1.id == selected_id and not &1.is_default))
    |> case do
      nil -> %{}
      preset -> %{system_prompt_override: preset.content}
    end
  end

  @title_max_length 60

  defp title_from_text(text) do
    case String.slice(text, 0, @title_max_length) do
      truncated when byte_size(truncated) < byte_size(text) -> truncated <> "…"
      truncated -> truncated
    end
  end

  defp title_source("", []), do: "New conversation"
  defp title_source("", filenames), do: "Attached: " <> Enum.join(filenames, ", ")
  defp title_source(text, _filenames), do: text

  defp append_attachment_note(text, []), do: text
  defp append_attachment_note("", filenames), do: "[Attached: #{Enum.join(filenames, ", ")}]"

  defp append_attachment_note(text, filenames),
    do: text <> "\n\n[Attached: #{Enum.join(filenames, ", ")}]"

  defp ingest_attachments(socket, message) do
    results =
      consume_uploaded_entries(socket, :attachment, fn %{path: tmp_path}, entry ->
        # The upload's tmp_path has no extension, but TextExtractor dispatches
        # on one — extract from a renamed copy, then drop it (unlike Materials,
        # chat attachments don't keep the original file around).
        extract_path = tmp_path <> Path.extname(entry.client_name)
        File.cp!(tmp_path, extract_path)

        try do
          result =
            with {:ok, text} <- TextExtractor.extract(extract_path),
                 {:ok, {document, _status}} <-
                   RAG.ingest_chat_upload(message, entry.client_name, text) do
              Chat.create_attachment(message.id, document.id, entry.client_name, entry.client_type)
              :ok
            else
              {:error, reason} -> {:error, entry.client_name, reason}
            end

          {:ok, result}
        after
          _ = File.rm(extract_path)
        end
      end)

    failed = Enum.filter(results, &match?({:error, _filename, _reason}, &1))

    Enum.each(failed, fn {:error, filename, reason} ->
      Logger.warning("Chat attachment ingest failed for #{filename}: #{inspect(reason)}")
    end)

    case failed do
      [] ->
        socket

      failures ->
        names = Enum.map_join(failures, ", ", fn {:error, filename, _reason} -> filename end)
        put_flash(socket, :error, "Couldn't process attachment(s): #{names}")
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
    # Tool-only assistant turns often have empty content (especially Ollama).
    # Inserting them would render an empty bubble ("skeleton") above the
    # tool pill — skip blank ones and keep waiting with a thinking indicator
    # for the next iteration while tools run / the follow-up stream starts.
    socket =
      socket
      |> stream_delete(:messages, streaming_placeholder(iteration, ""))
      |> maybe_insert_assistant_message(message)

    socket =
      if tool_calls == [] do
        # The final answer of the turn — by now every tool_result message
        # from this turn is already committed to the DB, even though it was
        # never streamed to this LiveView, so re-fetching is the only way
        # to pick up citations for what this exact answer is about to cite.
        citations = Chat.collect_citations(Chat.list_messages(socket.assigns.conversation.id))

        socket
        |> assign(citations: citations)
        |> maybe_redecorate_assistant_message(message, citations)
      else
        socket
        |> stream_insert(:messages, tool_call_indicator(iteration, tool_calls))
        |> stream_insert(:messages, streaming_placeholder(iteration + 1, ""))
      end

    {:noreply,
     assign(socket,
       turn_texts: Map.delete(socket.assigns.turn_texts, "turn-#{iteration}"),
       token_usage: add_token_usage(socket.assigns.token_usage, message)
     )}
  end

  def handle_info({:agent_turn_result, _ref, _iteration, _message, _tool_calls}, socket),
    do: {:noreply, socket}

  def handle_info({:agent_done, ref}, %{assigns: %{agent_ref: ref}} = socket) do
    {:noreply,
     socket
     |> bump_conversation_in_sidebar()
     |> assign(streaming: false, agent_ref: nil, agent_task_pid: nil)}
  end

  def handle_info({:agent_done, _ref}, socket), do: {:noreply, socket}

  def handle_info({:agent_stopped, ref, reason}, %{assigns: %{agent_ref: ref}} = socket) do
    {:noreply,
     socket
     |> stream_insert(:messages, stop_reason_notice(reason))
     |> bump_conversation_in_sidebar()
     |> assign(streaming: false, agent_ref: nil, agent_task_pid: nil)}
  end

  def handle_info({:agent_stopped, _ref, _reason}, socket), do: {:noreply, socket}

  def handle_info({:agent_error, ref, reason}, %{assigns: %{agent_ref: ref}} = socket) do
    error_text = format_agent_error(reason)

    {:noreply,
     socket
     |> clear_streaming_placeholders()
     |> stream_insert(:messages, error_message(error_text))
     |> assign(streaming: false, agent_ref: nil, agent_task_pid: nil, turn_texts: %{})
     |> put_flash(:error, "The assistant hit an error.")}
  end

  def handle_info({:agent_error, _ref, _reason}, socket), do: {:noreply, socket}

  defp bump_conversation_in_sidebar(%{assigns: %{conversation: %{id: id}}} = socket) do
    case Chat.get_conversation(id) do
      nil -> socket
      conversation -> stream_insert(socket, :conversations, conversation, at: 0)
    end
  end

  defp bump_conversation_in_sidebar(socket), do: socket

  defp clear_streaming_placeholders(socket) do
    # Iterations are 0-indexed and stop before `@max_iterations`, so the
    # last possible placeholder is `max_iterations - 1` (not inclusive of
    # `max_iterations` itself).
    Enum.reduce(0..(Agent.max_iterations() - 1), socket, fn iteration, sock ->
      stream_delete(sock, :messages, streaming_placeholder(iteration, ""))
    end)
  end

  defp error_message(text) do
    %{id: "error-#{System.unique_integer([:positive])}", role: :error, content: text}
  end

  defp stop_reason_notice(:max_tokens),
    do:
      error_message(
        "The response was cut off at the model's token length limit. Ask it to continue, or try a shorter question."
      )

  defp stop_reason_notice(:refusal),
    do: error_message("The model declined to answer that request.")

  defp stop_reason_notice(:error),
    do:
      error_message(
        "The model stopped with an unrecognized reason — the response above may be incomplete."
      )

  defp format_agent_error(:max_iterations_reached),
    do: "The assistant reached its tool-call limit before finishing. Try a narrower question."

  defp format_agent_error({:persist_failed, _changeset}),
    do: "Couldn't save the assistant's reply. Please try again."

  defp format_agent_error(:timeout),
    do:
      "The model took too long to respond. Local models can be slow after a tool call — try again, or switch to a faster model."

  defp format_agent_error(:unknown_backend),
    do:
      "This conversation's model backend is no longer available. Pick a different backend in the chat header."

  defp format_agent_error({:exception, %{message: message}}) when is_binary(message),
    do: message

  defp format_agent_error({:exception, exception}) when is_exception(exception),
    do: Exception.message(exception)

  defp format_agent_error(reason), do: EquuleusWeb.LLMErrorMessage.format(reason)

  defp token_usage(messages) do
    Enum.reduce(messages, %{input: 0, output: 0}, &add_token_usage(&2, &1))
  end

  defp add_token_usage(usage, message) do
    %{
      input: usage.input + (message.input_tokens || 0),
      output: usage.output + (message.output_tokens || 0)
    }
  end

  defp cost_label(_model, %{input: 0, output: 0}), do: nil

  defp cost_label(model, usage) do
    case Pricing.cost(model, usage.input, usage.output) do
      nil -> nil
      cost -> "~$" <> :erlang.float_to_binary(cost, decimals: 4)
    end
  end

  defp message_dom_id(%{id: id}), do: "message-#{id}"

  defp tool_call_indicator(iteration, tool_calls) do
    labels = Enum.map_join(tool_calls, " · ", &tool_status_label(&1.name))
    %{id: "tool-#{iteration}", role: :tool, content: labels}
  end

  # Friendly status copy for tool pills — keep in sync with `Equuleus.Chat.Tools`.
  defp tool_status_label("list_companies"), do: "Listing tracked companies…"
  defp tool_status_label("get_company_profile"), do: "Looking up company profile…"
  defp tool_status_label("get_financials"), do: "Getting financial reports…"
  defp tool_status_label("compare_companies"), do: "Comparing companies…"
  defp tool_status_label("search_knowledge_base"), do: "Searching knowledge base…"
  defp tool_status_label("get_filing_section"), do: "Reading filing section…"
  defp tool_status_label("search_materials"), do: "Searching materials…"
  defp tool_status_label("list_recent_filings"), do: "Listing recent filings…"
  defp tool_status_label(name) when is_binary(name), do: "Using #{name}…"

  # Blank assistant rows (tool-call-only turns) and persisted tool_result
  # rows aren't useful in the thread — the live tool pill already covers
  # the former, and the latter's JSON payload isn't meant for display.
  defp visible_messages(messages) do
    Enum.reject(messages, fn
      %{role: :assistant, content: content} -> blank_content?(content)
      %{role: :tool} -> true
      _ -> false
    end)
  end

  defp maybe_insert_assistant_message(socket, message) do
    if blank_content?(message.content) do
      socket
    else
      stream_insert(socket, :messages, decorate_message(message, socket.assigns.citations))
    end
  end

  # Final answer often arrives before citations are refreshed; re-insert with
  # the updated citation map so [source:N] markers linkify correctly.
  defp maybe_redecorate_assistant_message(socket, message, citations) do
    if blank_content?(message.content) do
      socket
    else
      stream_insert(socket, :messages, decorate_message(message, citations))
    end
  end

  defp blank_content?(nil), do: true
  defp blank_content?(""), do: true

  defp blank_content?(content) when is_binary(content),
    do: String.trim(content) == ""

  defp active?(nil, _id), do: false
  defp active?(%{id: current_id}, id), do: current_id == id

  defp decorate_messages(messages, citations),
    do: Enum.map(messages, &decorate_message(&1, citations))

  defp decorate_message(%{role: role} = message, citations)
       when role in [:assistant, :user] do
    Map.put(message, :rendered_html, render_markdown_html(message.content, citations))
  end

  defp decorate_message(message, _citations), do: message

  # Stream deltas as plain text (escaped by HEEx) — full markdown+citation
  # render runs once on `:agent_turn_result` via `decorate_message/2`.
  defp streaming_placeholder(iteration, ""),
    do: %{id: "turn-#{iteration}", role: :thinking, content: "", rendered_html: nil}

  defp streaming_placeholder(iteration, text) do
    %{
      id: "turn-#{iteration}",
      role: :assistant,
      content: text,
      rendered_html: nil
    }
  end

  defp render_markdown_html(nil, _citations), do: ""
  defp render_markdown_html("", _citations), do: ""

  defp render_markdown_html(text, citations) do
    text |> linkify_citations(citations) |> MDEx.to_html!(@mdex_options)
  end

  @citation_pattern ~r/\[source:(\d+)\]/

  # search_knowledge_base/search_materials tool results carry [source:N]
  # markers the model is instructed to cite with; this turns each one into
  # a real link to that source's document (or, if the source has no URL —
  # an uploaded file, say — a plain "[N: title]" so the citation still
  # names what it's pointing at instead of showing the raw marker).
  defp linkify_citations(text, citations) do
    Regex.replace(@citation_pattern, text, fn full, n_str ->
      case citation_lookup(citations, n_str) do
        %{url: url, title: title} when is_binary(url) and url != "" ->
          if safe_citation_url?(url) do
            "[#{n_str}](#{url} \"#{markdown_safe(title)}\")"
          else
            "**[#{n_str}: #{markdown_safe(title)}]**"
          end

        %{title: title} when is_binary(title) ->
          "**[#{n_str}: #{markdown_safe(title)}]**"

        _ ->
          full
      end
    end)
  end

  defp citation_lookup(citations, n_str) do
    case Integer.parse(n_str) do
      {n, ""} -> Map.get(citations, n)
      _ -> nil
    end
  end

  defp safe_citation_url?(url) when is_binary(url) do
    uri = URI.parse(url)
    uri.scheme in ["http", "https"] and is_binary(uri.host) and uri.host != ""
  rescue
    _ -> false
  end

  defp safe_citation_url?(_), do: false

  defp markdown_safe(text), do: String.replace(text || "", ["\"", "[", "]", "(", ")"], "")

  defp message_body(%{rendered_html: html}) when is_binary(html) and html != "",
    do: Phoenix.HTML.raw(html)

  defp message_body(%{content: content}), do: content
  defp message_body(_), do: ""

  defp upload_error_messages(upload) do
    general = Enum.map(upload.errors, &upload_error_to_string/1)

    per_entry =
      Enum.flat_map(upload.entries, fn entry ->
        Enum.map(upload_errors(upload, entry), &upload_error_to_string/1)
      end)

    general ++ per_entry
  end

  defp upload_error_to_string(:too_large), do: "File is too large (max 20MB)."
  defp upload_error_to_string(:not_accepted), do: "Unsupported file type."
  defp upload_error_to_string(:too_many_files), do: "Up to 5 files at a time."
  defp upload_error_to_string(other), do: to_string(other)

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} active_tab={:chat} chat_nav_path={@chat_nav_path}>
      <div class="flex gap-4 h-[calc(100vh-8rem)]">
        <.panel class="w-64 shrink-0 p-3 flex flex-col overflow-hidden">
          <.link
            patch={~p"/"}
            id="new-conversation"
            class="btn btn-primary btn-sm w-full mb-3 shrink-0"
          >
            <.icon name="hero-plus" class="size-4" /> New chat
          </.link>

          <ul id="conversations" phx-update="stream" class="space-y-1 flex-1 min-h-0 overflow-y-auto">
            <li :for={{dom_id, conversation} <- @streams.conversations} id={dom_id}>
              <.list_nav_item
                patch={~p"/conversations/#{conversation.id}"}
                active={active?(@conversation, conversation.id)}
              >
                {conversation.title || "New conversation"}
                <:actions>
                  <button
                    type="button"
                    phx-click="delete_conversation"
                    phx-value-id={conversation.id}
                    class="opacity-0 group-hover:opacity-100 text-base-content/50 hover:text-error"
                    aria-label="Delete conversation"
                  >
                    <.icon name="hero-trash" class="size-3.5" />
                  </button>
                </:actions>
              </.list_nav_item>
            </li>
          </ul>
        </.panel>

        <.panel class="flex-1 flex flex-col p-4 min-w-0">
          <div
            :if={is_nil(@conversation)}
            class="flex items-center gap-2 mb-3"
          >
            <label for="prompt-preset-picker" class="text-xs text-base-content/60">
              Scenario
            </label>
            <form phx-change="select_prompt_preset" id="prompt-preset-form">
              <select id="prompt-preset-picker" name="prompt_preset_id" class="select select-sm">
                <option
                  :for={preset <- @prompt_presets}
                  value={preset.id}
                  selected={preset.id == @selected_prompt_preset_id}
                >
                  {preset.name}
                </option>
              </select>
            </form>
          </div>

          <div :if={@conversation} class="flex items-center justify-between mb-3">
            <h1 class="text-base font-semibold truncate">{@conversation.title}</h1>
            <div class="flex items-center gap-3">
              <span id="token-usage" class="text-xs text-base-content/50 whitespace-nowrap">
                {@token_usage.input} in · {@token_usage.output} out
                <span :if={cost_label(@conversation.model, @token_usage)}>
                  · {cost_label(@conversation.model, @token_usage)}
                </span>
              </span>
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
          </div>

          <div id="messages" phx-update="stream" class="flex-1 overflow-y-auto space-y-3 pr-1">
            <div
              id="messages-empty"
              class="hidden only:flex h-full items-center justify-center text-center text-sm text-base-content/60"
            >
              Ask about a tracked company's financials or filings to get started.
            </div>
            <.chat_message
              :for={{dom_id, message} <- @streams.messages}
              id={dom_id}
              role={message.role}
            >
              {message_body(message)}
            </.chat_message>
          </div>

          <.form
            for={to_form(%{})}
            id={"composer-#{@composer_key}"}
            phx-submit="send_message"
            phx-change="validate"
            phx-drop-target={@uploads.attachment.ref}
            class="mt-3 space-y-2"
          >
            <div
              :if={@uploads.attachment.entries != [] or @uploads.attachment.errors != []}
              class="flex flex-wrap items-center gap-2"
            >
              <.status_badge
                :for={entry <- @uploads.attachment.entries}
                id={"chat-upload-entry-#{entry.ref}"}
                tone={:outline}
                class="gap-1"
              >
                <span class="truncate max-w-40">{entry.client_name}</span>
                <button
                  type="button"
                  phx-click="cancel_upload"
                  phx-value-ref={entry.ref}
                  aria-label="Remove attachment"
                >
                  <.icon name="hero-x-mark" class="size-3" />
                </button>
              </.status_badge>
              <span
                :for={msg <- upload_error_messages(@uploads.attachment)}
                class="text-xs text-error"
              >
                {msg}
              </span>
            </div>

            <div class="flex items-start gap-2">
              <div class="flex-1 min-w-0">
                <div class="fieldset mb-2">
                  <textarea
                    name="text"
                    id={"composer-input-#{@composer_key}"}
                    rows="2"
                    class="textarea w-full"
                    placeholder="Ask about a tracked company's financials or filings…"
                    disabled={@streaming}
                    phx-hook="ComposerSubmit"
                  ></textarea>
                </div>
              </div>
              <div class="mt-1 flex flex-col gap-2">
                <.button
                  :if={not @streaming}
                  type="submit"
                  variant="primary"
                  class="btn btn-sm btn-primary border-0"
                >
                  <.icon name="hero-paper-airplane" class="size-4" />
                </.button>
                <button
                  :if={@streaming}
                  type="button"
                  id="stop-generation"
                  phx-click="stop_generation"
                  class="btn btn-sm btn-ghost border border-base-content/20"
                  aria-label="Stop generating"
                  title="Stop generating"
                >
                  <.icon name="hero-stop" class="size-4" />
                </button>
                <label
                  class={[
                    "btn btn-ghost btn-sm",
                    if(@streaming, do: "btn-disabled pointer-events-none", else: "cursor-pointer")
                  ]}
                  title="Attach a file"
                  aria-disabled={@streaming}
                >
                  <.icon name="hero-paper-clip" class="size-4" />
                  <.live_file_input
                    upload={@uploads.attachment}
                    class="hidden"
                    disabled={@streaming}
                  />
                </label>
              </div>
            </div>
          </.form>
        </.panel>
      </div>
    </Layouts.app>
    """
  end
end
