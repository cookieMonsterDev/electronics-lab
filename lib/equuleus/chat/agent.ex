defmodule Equuleus.Chat.Agent do
  @moduledoc """
  The manual agentic loop: builds provider-shaped message history from a
  conversation's `Equuleus.Chat.Message` rows, streams a turn from the
  configured backend (`Equuleus.LLM.stream_chat/5`, so tools *and* live text
  deltas both work), executes `Equuleus.Chat.Tools` when the model asks to,
  persists every turn, and loops until the model gives a final answer or
  `@max_iterations` is hit.

  Sends progress to `pid`:

    * `{:agent_turn_delta, ref, iteration, text}` — a text delta for the
      given turn (0-indexed; a turn can be a tool call, a final answer, or
      both if the model narrates before calling a tool)
    * `{:agent_turn_result, ref, iteration, message, tool_calls}` — the turn
      finished and its `Equuleus.Chat.Message` is persisted; `tool_calls` is
      `response.tool_calls` (`[]` for a final turn) so the UI can show which
      tools ran
    * `{:agent_done, ref}` — the whole loop finished with a final answer
      (backend `stop_reason` `:end_turn` or `:pause_turn`)
    * `{:agent_stopped, ref, stop_reason}` — the turn's message was
      persisted and sent as an `:agent_turn_result` like a normal final
      answer, but the backend's `stop_reason` was `:max_tokens`, `:refusal`,
      or `:error` — the content (if any) may be truncated, declined, or
      otherwise not a clean completion, so the UI should flag it rather
      than treat it as done
    * `{:agent_error, ref, reason}` — aborted with no turn persisted
      (backend/network error, timeout, `:max_iterations_reached`, or
      `{:persist_failed, changeset}` if the assistant's own turn couldn't
      be saved)
  """

  require Logger

  alias Equuleus.Chat
  alias Equuleus.Chat.RunTracker
  alias Equuleus.Chat.Tools
  alias Equuleus.LLM

  @max_iterations 8
  # Local models (and follow-up turns with large tool payloads) often need
  # far longer than a cloud API call — give the stream room before aborting.
  @stream_timeout :timer.minutes(10)
  # Soft cap on reconstructed history sent to the model each iteration.
  # Prefer persisted token counts; fall back to a rough char/4 estimate.
  @context_token_budget 100_000

  @doc "Maximum tool/answer iterations per `run/2` (also used by the chat UI)."
  @spec max_iterations() :: pos_integer()
  def max_iterations, do: @max_iterations

  @system_prompt """
  You are Equuleus, a financial research assistant grounded in the user's
  local knowledge base of tracked companies' SEC filings and financial
  facts. Prefer tool data over your own memory: call get_financials for
  exact numbers and search_knowledge_base for qualitative filing text, and
  say plainly when data is missing or stale rather than guessing. Cite
  search_knowledge_base results with [source:N] markers. You provide
  analysis and information, not investment advice or a recommendation to
  buy or sell — say so if asked to make one.
  """

  @doc """
  Starts the agent loop for `conversation` in a supervised task, returning
  `{:ok, ref, task_pid}` immediately.

  Progress is broadcast on `Chat.agent_topic/1` so LiveViews can reattach
  after a remount, and optionally also sent to `notify_pid` (tests/evals).
  Callers that want to cancel should use `Chat.cancel_agent_run/1` (or
  `Task.Supervisor.terminate_child/2` on `task_pid`) — do **not** cancel
  merely because ChatLive navigated away.
  """
  @spec run(map(), pid() | nil) :: {:ok, reference(), pid()}
  def run(conversation, notify_pid \\ nil) do
    ref = make_ref()

    {:ok, task_pid} =
      Task.Supervisor.start_child(Equuleus.TaskSupervisor, fn ->
        run_loop(conversation, ref, notify_pid)
      end)

    # Register from the caller so we never `receive` inside a LiveView
    # GenServer callback (that handshake deadlocks the LV event loop).
    :ok = RunTracker.register(conversation.id, ref, task_pid)
    {:ok, ref, task_pid}
  end

  # `Task.Supervisor.start_child/2` is deliberately unlinked from the
  # caller (a LiveView crashing every time the agent does would be worse
  # than the bug it's supervising against), so without this rescue an
  # unhandled exception here would vanish silently and leave the UI stuck
  # on "thinking" forever instead of surfacing an error.
  defp run_loop(conversation, ref, notify_pid) do
    loop(conversation, ref, notify_pid, 0)
  rescue
    exception ->
      notify(conversation.id, notify_pid, {:agent_error, ref, {:exception, exception}})
      reraise exception, __STACKTRACE__
  end

  defp loop(conversation, ref, notify_pid, iteration) when iteration < @max_iterations do
    # `backend_tool_defs/1` and `to_backend_message/2` below only match the
    # known backend names — a conversation created against a backend this
    # build no longer registers (a stale row after a backend is removed,
    # say) would otherwise blow up on a FunctionClauseError instead of the
    # `{:error, :unknown_backend}` `LLM.backend_module/1` already reports.
    with {:ok, _module} <- LLM.backend_module(conversation.backend) do
      messages = build_messages(conversation)
      tools = backend_tool_defs(conversation.backend)
      opts = [model: conversation.model, system: system_prompt(conversation)]

      case LLM.stream_chat(conversation.backend, messages, tools, opts, self()) do
        {:ok, stream_ref, stream_pid} ->
          case with_stream_cleanup(stream_pid, fn ->
                 await_stream(stream_ref, stream_pid, conversation.id, ref, iteration, notify_pid)
               end) do
            {:ok, response} -> handle_turn(conversation, response, ref, notify_pid, iteration)
            {:error, reason} -> notify(conversation.id, notify_pid, {:agent_error, ref, reason})
          end

        {:error, reason} ->
          notify(conversation.id, notify_pid, {:agent_error, ref, reason})
      end
    else
      {:error, reason} -> notify(conversation.id, notify_pid, {:agent_error, ref, reason})
    end
  end

  defp loop(conversation, ref, notify_pid, _iteration) do
    notify(conversation.id, notify_pid, {:agent_error, ref, :max_iterations_reached})
  end

  # A reaper monitors this agent task and kills `stream_pid` if we are
  # brutally killed (Task.Supervisor children use `:brutal_kill`, so
  # `try/after` would not run). On a normal return we kill the reaper and
  # terminate any still-alive stream child ourselves.
  defp with_stream_cleanup(stream_pid, fun) when is_pid(stream_pid) and is_function(fun, 0) do
    agent_pid = self()

    reaper =
      spawn(fn ->
        ref = Process.monitor(agent_pid)

        receive do
          {:DOWN, ^ref, :process, ^agent_pid, _reason} ->
            _ = Task.Supervisor.terminate_child(Equuleus.TaskSupervisor, stream_pid)
        end
      end)

    try do
      fun.()
    after
      Process.exit(reaper, :kill)

      if Process.alive?(stream_pid) do
        _ = Task.Supervisor.terminate_child(Equuleus.TaskSupervisor, stream_pid)
      end
    end
  end

  defp await_stream(stream_ref, task_pid, conversation_id, ref, iteration, notify_pid) do
    receive do
      {:llm_stream_delta, ^stream_ref, text} ->
        notify(conversation_id, notify_pid, {:agent_turn_delta, ref, iteration, text})
        await_stream(stream_ref, task_pid, conversation_id, ref, iteration, notify_pid)

      {:llm_stream_end, ^stream_ref, response} ->
        {:ok, response}

      {:llm_stream_error, ^stream_ref, reason} ->
        {:error, reason}
    after
      stream_timeout() ->
        # The backend's own task is still running the HTTP request (or
        # stuck waiting on one) — abandoning it here without cancelling
        # would leak it and let it keep sending stream messages nobody's
        # listening for anymore. `with_stream_cleanup/2`'s `after` also
        # terminates, but killing here fails fast so we don't wait on it.
        _ = Task.Supervisor.terminate_child(Equuleus.TaskSupervisor, task_pid)
        {:error, :timeout}
    end
  end

  defp stream_timeout,
    do: Application.get_env(:equuleus, __MODULE__, [])[:stream_timeout] || @stream_timeout

  defp handle_turn(conversation, %{stop_reason: :tool_use} = response, ref, notify_pid, iteration) do
    case persist_assistant_turn(conversation, response) do
      {:ok, message} ->
        notify(
          conversation.id,
          notify_pid,
          {:agent_turn_result, ref, iteration, message, response.tool_calls}
        )

        run_tools(conversation, response.tool_calls)
        loop(conversation, ref, notify_pid, iteration + 1)

      {:error, changeset} ->
        notify(conversation.id, notify_pid, {:agent_error, ref, {:persist_failed, changeset}})
    end
  end

  # Truncated, refused, or unrecognized stop reasons still get their
  # (possibly partial) content persisted and shown — the message isn't
  # lost — but the loop doesn't report `:agent_done`, since that's reserved
  # for a genuine natural stop the UI can treat as a clean, complete answer.
  defp handle_turn(conversation, %{stop_reason: reason} = response, ref, notify_pid, iteration)
       when reason in [:max_tokens, :refusal, :error] do
    case persist_assistant_turn(conversation, response) do
      {:ok, message} ->
        notify(conversation.id, notify_pid, {:agent_turn_result, ref, iteration, message, []})
        Chat.touch_conversation(conversation)
        notify(conversation.id, notify_pid, {:agent_stopped, ref, reason})

      {:error, changeset} ->
        notify(conversation.id, notify_pid, {:agent_error, ref, {:persist_failed, changeset}})
    end
  end

  # :end_turn / :pause_turn — a genuine natural stop.
  defp handle_turn(conversation, response, ref, notify_pid, iteration) do
    case persist_assistant_turn(conversation, response) do
      {:ok, message} ->
        notify(conversation.id, notify_pid, {:agent_turn_result, ref, iteration, message, []})
        Chat.touch_conversation(conversation)
        notify(conversation.id, notify_pid, {:agent_done, ref})

      {:error, changeset} ->
        notify(conversation.id, notify_pid, {:agent_error, ref, {:persist_failed, changeset}})
    end
  end

  defp notify(conversation_id, notify_pid, message) do
    track_run(conversation_id, message)
    Chat.broadcast_agent(conversation_id, message)
    if is_pid(notify_pid), do: send(notify_pid, message)
    :ok
  end

  defp track_run(conversation_id, {:agent_turn_delta, _ref, iteration, text}) do
    RunTracker.append_delta(conversation_id, iteration, text)
  end

  defp track_run(conversation_id, {:agent_turn_result, _ref, iteration, _message, tool_calls}) do
    RunTracker.record_turn_result(conversation_id, iteration, tool_calls)
  end

  defp track_run(conversation_id, {:agent_done, ref}) do
    RunTracker.finish(conversation_id, ref)
  end

  defp track_run(conversation_id, {:agent_stopped, ref, _reason}) do
    RunTracker.finish(conversation_id, ref)
  end

  defp track_run(conversation_id, {:agent_error, ref, _reason}) do
    RunTracker.finish(conversation_id, ref)
  end

  defp track_run(_conversation_id, _message), do: :ok

  defp persist_assistant_turn(conversation, response) do
    content_blocks =
      Enum.map(response.tool_calls, fn tc ->
        %{"type" => "tool_use", "id" => tc.id, "name" => tc.name, "input" => tc.input}
      end)

    Chat.create_message(conversation.id, %{
      role: :assistant,
      content: response.content,
      content_blocks: content_blocks,
      input_tokens: response.input_tokens,
      output_tokens: response.output_tokens
    })
  end

  defp run_tools(conversation, tool_calls) do
    Enum.each(tool_calls, fn %{id: id, name: name, input: input} ->
      result =
        case Tools.execute(name, input) do
          {:ok, data} -> Jason.encode!(data)
          {:error, reason} -> Jason.encode!(%{error: to_string(reason)})
        end

      case Chat.create_message(conversation.id, %{
             role: :tool,
             content_blocks: [
               %{
                 "type" => "tool_result",
                 "tool_use_id" => id,
                 "name" => name,
                 "content" => result
               }
             ]
           }) do
        {:ok, _message} ->
          :ok

        {:error, changeset} ->
          # Not fatal to the turn (the model already has its answer to work
          # with in-memory) — logged rather than raised, but the next turn's
          # rebuilt history will be missing this tool_result, which some
          # backends reject if a tool_use has no matching result.
          Logger.error(
            "Equuleus.Chat.Agent: failed to persist tool_result for #{name}: #{inspect(changeset)}"
          )
      end
    end)
  end

  # Precedence: a per-conversation override wins; otherwise the preset
  # marked default in the `prompt_presets` table (seeded with the text
  # below as "Financial research" — see the create_prompt_presets
  # migration); `@system_prompt` is the final fallback for the edge case
  # where the table is empty (a fresh test DB before seeding, or every
  # preset having been deleted).
  defp system_prompt(conversation) do
    conversation.system_prompt_override || default_preset_prompt() || @system_prompt
  end

  defp default_preset_prompt do
    case Chat.default_prompt_preset() do
      nil -> nil
      preset -> preset.content
    end
  end

  defp build_messages(conversation) do
    conversation.id
    |> Chat.list_messages()
    |> trim_to_context_budget()
    |> Enum.map(&to_backend_message(&1, conversation.backend))
  end

  # Trim oldest units first until under budget. An assistant `tool_use`
  # turn and all of its following `:tool` results are one unit so we never
  # keep an orphaned `tool_result` after dropping its `tool_use`.
  defp trim_to_context_budget(messages) do
    {kept_units, _tokens} =
      messages
      |> group_into_trim_units()
      |> Enum.reverse()
      |> Enum.reduce({[], 0}, fn unit, {acc, tokens} ->
        cost = Enum.reduce(unit, 0, fn message, sum -> sum + message_token_cost(message) end)

        if tokens + cost > @context_token_budget and acc != [] do
          {acc, tokens}
        else
          {[unit | acc], tokens + cost}
        end
      end)

    Enum.flat_map(kept_units, & &1)
  end

  defp group_into_trim_units([]), do: []

  # Orphaned tool results at the head (no preceding tool_use) must not be
  # sent to providers — drop them rather than emitting a broken pair.
  defp group_into_trim_units([%{role: :tool} | rest]), do: group_into_trim_units(rest)

  defp group_into_trim_units([%{role: :assistant, content_blocks: blocks} = assistant | rest])
       when is_list(blocks) and blocks != [] do
    if Enum.any?(blocks, &tool_use_block?/1) do
      {tools, rest} = Enum.split_while(rest, &(&1.role == :tool))
      [[assistant | tools] | group_into_trim_units(rest)]
    else
      [[assistant] | group_into_trim_units(rest)]
    end
  end

  defp group_into_trim_units([message | rest]), do: [[message] | group_into_trim_units(rest)]

  defp tool_use_block?(%{"type" => "tool_use"}), do: true
  defp tool_use_block?(%{type: "tool_use"}), do: true
  defp tool_use_block?(_), do: false

  defp message_token_cost(message) do
    input = message.input_tokens || 0
    output = message.output_tokens || 0

    if input + output > 0 do
      input + output
    else
      content_chars = byte_size(message.content || "")
      blocks_chars = Jason.encode!(message.content_blocks || []) |> byte_size()
      div(content_chars + blocks_chars, 4) + 1
    end
  end

  # Gemini's Contents.Content uses `parts`, not OpenAI/Anthropic-style
  # `content` — sending `content` on a user turn triggers a 400:
  # "Unknown name \"content\" at 'contents[0]'".
  defp to_backend_message(%{role: :user} = message, "gemini"),
    do: %{role: "user", parts: [%{text: message.content || ""}]}

  defp to_backend_message(%{role: :user} = message, _backend),
    do: %{role: "user", content: message.content || ""}

  defp to_backend_message(%{role: :assistant} = message, "anthropic") do
    blocks =
      [text_block(message.content) | Enum.map(message.content_blocks, &anthropic_tool_use/1)]
      |> Enum.reject(&is_nil/1)

    %{role: "assistant", content: blocks}
  end

  defp to_backend_message(%{role: :assistant} = message, "ollama") do
    base = %{role: "assistant", content: message.content || ""}

    case message.content_blocks do
      [] -> base
      blocks -> Map.put(base, :tool_calls, Enum.map(blocks, &ollama_tool_call/1))
    end
  end

  defp to_backend_message(%{role: :assistant} = message, "openai") do
    base = %{role: "assistant", content: message.content}

    case message.content_blocks do
      [] -> base
      blocks -> Map.put(base, :tool_calls, Enum.map(blocks, &openai_tool_call/1))
    end
  end

  defp to_backend_message(%{role: :assistant} = message, "gemini") do
    parts =
      [
        gemini_text_part(message.content)
        | Enum.map(message.content_blocks, &gemini_function_call/1)
      ]
      |> Enum.reject(&is_nil/1)

    %{role: "model", parts: parts}
  end

  defp to_backend_message(%{role: :tool} = message, "anthropic") do
    block = tool_result_block(message)

    %{
      role: "user",
      content: [
        %{type: "tool_result", tool_use_id: block["tool_use_id"], content: block["content"]}
      ]
    }
  end

  defp to_backend_message(%{role: :tool} = message, "ollama") do
    %{role: "tool", content: tool_result_block(message)["content"]}
  end

  defp to_backend_message(%{role: :tool} = message, "openai") do
    block = tool_result_block(message)
    %{role: "tool", tool_call_id: block["tool_use_id"], content: block["content"]}
  end

  defp to_backend_message(%{role: :tool} = message, "gemini") do
    block = tool_result_block(message)

    %{
      role: "user",
      parts: [
        %{
          functionResponse: %{name: block["name"], response: decode_tool_result(block["content"])}
        }
      ]
    }
  end

  # A tool-result message is only ever persisted with exactly one block
  # (see `run_tools/2`), but a `[block] = message.content_blocks` match
  # would crash the whole turn on a message that somehow has zero or
  # several — fall back to the first block, or an empty one, instead.
  defp tool_result_block(%{content_blocks: [block | _]}), do: block
  defp tool_result_block(_message), do: %{}

  defp text_block(nil), do: nil
  defp text_block(""), do: nil
  defp text_block(text), do: %{type: "text", text: text}

  defp gemini_text_part(nil), do: nil
  defp gemini_text_part(""), do: nil
  defp gemini_text_part(text), do: %{text: text}

  defp anthropic_tool_use(block),
    do: %{type: "tool_use", id: block["id"], name: block["name"], input: block["input"]}

  defp ollama_tool_call(block),
    do: %{function: %{name: block["name"], arguments: block["input"]}}

  # OpenAI's wire format wants a JSON *string* for tool call arguments
  # (unlike Ollama's/Gemini's native objects), and needs the call's `id`
  # echoed back so a matching `tool_call_id` on the result can reference it.
  defp openai_tool_call(block),
    do: %{
      id: block["id"],
      type: "function",
      function: %{name: block["name"], arguments: Jason.encode!(block["input"] || %{})}
    }

  defp gemini_function_call(block),
    do: %{functionCall: %{name: block["name"], args: block["input"] || %{}}}

  # A tool result's `content` is always a JSON-encoded string (see
  # `run_tools/2`) — Gemini's `functionResponse.response` wants the
  # decoded object back, not the raw string.
  defp decode_tool_result(nil), do: %{}

  defp decode_tool_result(content) do
    case Jason.decode(content) do
      {:ok, decoded} -> decoded
      {:error, _reason} -> %{}
    end
  end

  defp backend_tool_defs("anthropic") do
    Enum.map(Tools.definitions(), fn t ->
      %{name: t.name, description: t.description, input_schema: t.parameters}
    end)
  end

  defp backend_tool_defs(backend) when backend in ["ollama", "openai"] do
    Enum.map(Tools.definitions(), fn t ->
      %{
        type: "function",
        function: %{name: t.name, description: t.description, parameters: t.parameters}
      }
    end)
  end

  defp backend_tool_defs("gemini") do
    [
      %{
        functionDeclarations: Enum.map(Tools.definitions(), &gemini_function_declaration/1)
      }
    ]
  end

  # Gemini rejects OBJECT schemas with empty `properties` (400: "should be
  # non-empty for OBJECT type"). Parameterless tools must omit `parameters`
  # entirely rather than send `%{"type" => "object", "properties" => %{}}`.
  defp gemini_function_declaration(%{name: name, description: description, parameters: parameters}) do
    declaration = %{name: name, description: description}

    case gemini_parameters(parameters) do
      nil -> declaration
      params -> Map.put(declaration, :parameters, params)
    end
  end

  defp gemini_parameters(%{"properties" => properties} = parameters)
       when map_size(properties) > 0 do
    case parameters do
      %{"required" => []} -> Map.delete(parameters, "required")
      _ -> parameters
    end
  end

  defp gemini_parameters(_parameters), do: nil
end
