defmodule Equuleus.Chat.Agent do
  @moduledoc """
  The manual agentic loop: rebuilds a valid, budget-trimmed history from a
  conversation's `Equuleus.Chat.Message` rows, has the backend encode it
  (`Equuleus.LLM.encode_messages/2`), streams a turn
  (`Equuleus.LLM.stream_chat/5`, so tools *and* live text deltas both
  work), executes `Equuleus.Chat.Tools` when the model asks to, persists
  every turn, and loops until the model gives a final answer or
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
      (backend/network error, timeout, `:max_iterations_reached`,
      `{:persist_failed, changeset}` if the assistant's own turn couldn't
      be saved, or `{:exception, exception}` / `{:exit, reason}` if the
      loop itself crashed)
  """

  require Logger

  alias Equuleus.Chat
  alias Equuleus.Chat.Message
  alias Equuleus.Chat.RunTracker
  alias Equuleus.Chat.Tools
  alias Equuleus.LLM
  alias Equuleus.LLM.Backend.Shared

  @max_iterations 8
  # Local models (and follow-up turns with large tool payloads) often need
  # far longer than a cloud API call — give the stream room before aborting.
  @stream_timeout :timer.minutes(10)
  # Soft cap on reconstructed history sent to the model each iteration,
  # estimated per message (see `message_token_cost/1`).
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
  merely because ChatLive navigated away. Starting a run for a
  conversation that already has one in flight cancels the older run.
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
  # than the bug it's supervising against), so without this rescue/catch
  # a crash here would vanish silently and leave the UI stuck on
  # "thinking" forever instead of surfacing an error.
  defp run_loop(conversation, ref, notify_pid) do
    run_state = %{
      opts: [model: conversation.model, system: system_prompt(conversation)],
      tool_context: %{
        conversation_id: conversation.id,
        citation_offset: citation_offset(Chat.list_messages(conversation.id))
      }
    }

    loop(conversation, ref, notify_pid, 0, run_state)
  rescue
    exception ->
      notify(conversation.id, notify_pid, {:agent_error, ref, {:exception, exception}})
      reraise exception, __STACKTRACE__
  catch
    :exit, reason ->
      notify(conversation.id, notify_pid, {:agent_error, ref, {:exit, reason}})
      exit(reason)
  end

  # `run_state` holds what stays fixed for the whole run (backend opts with
  # the resolved system prompt) plus the tool context, whose citation
  # offset `run_tools/3` advances as searches number new sources.
  defp loop(conversation, ref, notify_pid, iteration, run_state)
       when iteration < @max_iterations do
    %{backend: backend} = conversation
    history = build_history(Chat.list_messages(conversation.id))

    with {:ok, messages} <- LLM.encode_messages(backend, history),
         {:ok, tools} <- LLM.encode_tools(backend, Tools.definitions()),
         {:ok, stream_ref, stream_pid} <-
           LLM.stream_chat(backend, messages, tools, run_state.opts, self()),
         {:ok, response} <-
           with_stream_cleanup(stream_pid, fn ->
             await_stream(stream_ref, stream_pid, conversation.id, ref, iteration, notify_pid)
           end) do
      handle_turn(
        conversation,
        with_tool_call_ids(response),
        ref,
        notify_pid,
        iteration,
        run_state
      )
    else
      {:error, reason} -> notify(conversation.id, notify_pid, {:agent_error, ref, reason})
    end
  end

  defp loop(conversation, ref, notify_pid, _iteration, _run_state) do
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

  defp handle_turn(
         conversation,
         %{stop_reason: :tool_use} = response,
         ref,
         notify_pid,
         iteration,
         run_state
       ) do
    case persist_assistant_turn(conversation, response) do
      {:ok, message} ->
        notify(
          conversation.id,
          notify_pid,
          {:agent_turn_result, ref, iteration, message, response.tool_calls}
        )

        tool_context = run_tools(conversation, response.tool_calls, run_state.tool_context)

        loop(conversation, ref, notify_pid, iteration + 1, %{
          run_state
          | tool_context: tool_context
        })

      {:error, changeset} ->
        notify(conversation.id, notify_pid, {:agent_error, ref, {:persist_failed, changeset}})
    end
  end

  # Every other stop reason ends the loop. Truncated, refused, or
  # unrecognized stops still get their (possibly partial) content persisted
  # and shown, but report `:agent_stopped` — `:agent_done` is reserved for a
  # genuine natural stop the UI can treat as a clean, complete answer.
  defp handle_turn(conversation, response, ref, notify_pid, iteration, _run_state) do
    case persist_assistant_turn(conversation, response) do
      {:ok, message} ->
        notify(conversation.id, notify_pid, {:agent_turn_result, ref, iteration, message, []})
        Chat.touch_conversation(conversation)
        notify(conversation.id, notify_pid, final_event(ref, response.stop_reason))

      {:error, changeset} ->
        notify(conversation.id, notify_pid, {:agent_error, ref, {:persist_failed, changeset}})
    end
  end

  defp final_event(ref, reason) when reason in [:max_tokens, :refusal, :error],
    do: {:agent_stopped, ref, reason}

  defp final_event(ref, _end_turn_or_pause_turn), do: {:agent_done, ref}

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

  # Ollama and Gemini don't assign tool call ids. One is generated before
  # persisting so results pair by id and the history replays on backends
  # that reject a `nil` id (OpenAI, Anthropic).
  defp with_tool_call_ids(response),
    do: %{response | tool_calls: Enum.map(response.tool_calls, &ensure_tool_call_id/1)}

  defp ensure_tool_call_id(%{id: id} = tool_call) when is_binary(id) and id != "", do: tool_call
  defp ensure_tool_call_id(tool_call), do: %{tool_call | id: generate_tool_call_id()}

  defp generate_tool_call_id,
    do: "call_" <> Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)

  defp persist_assistant_turn(conversation, response) do
    tool_uses = Enum.map(response.tool_calls, &tool_use_block/1)

    Chat.create_message(conversation.id, %{
      role: :assistant,
      content: response.content,
      content_blocks: response.thinking_blocks ++ tool_uses,
      input_tokens: response.input_tokens,
      output_tokens: response.output_tokens
    })
  end

  # Gemini's `thoughtSignature` must be replayed with its function call.
  defp tool_use_block(tool_call) do
    block = %{
      "type" => "tool_use",
      "id" => tool_call.id,
      "name" => tool_call.name,
      "input" => tool_call.input
    }

    case tool_call[:thought_signature] do
      nil -> block
      signature -> Map.put(block, "thought_signature", signature)
    end
  end

  # Each search numbers its sources after the highest citation already
  # numbered, so `[source:N]` stays unique across the whole conversation.
  # The offset advances even when a result fails to persist, so a later
  # search in this run never reuses numbers this one handed out.
  defp run_tools(conversation, tool_calls, tool_context) do
    Enum.reduce(tool_calls, tool_context, fn %{id: id, name: name, input: input}, context ->
      {content, last_citation} = execute_tool(name, input, context)
      persist_tool_result(conversation, id, name, content)
      %{context | citation_offset: max(context.citation_offset, last_citation)}
    end)
  end

  defp persist_tool_result(conversation, id, name, content) do
    case Chat.create_message(conversation.id, %{
           role: :tool,
           content_blocks: [
             %{
               "type" => "tool_result",
               "tool_use_id" => id,
               "name" => name,
               "content" => content
             }
           ]
         }) do
      {:ok, _message} ->
        :ok

      {:error, changeset} ->
        # Not fatal: `build_history/1` synthesizes an error result for the
        # unanswered tool_use, so the next request is still well-formed.
        Logger.error(
          "Equuleus.Chat.Agent: failed to persist tool_result for #{name}: #{inspect(changeset)}"
        )
    end
  end

  # A tool must always produce a result: the assistant's tool_use turn is
  # already persisted, so a crash here would otherwise end the run with an
  # unanswered tool call. Returns the JSON-encoded result and the highest
  # `[source:N]` it numbered (0 if none).
  defp execute_tool(name, input, context) do
    case Tools.execute(name, input, context) do
      {:ok, data} -> {Jason.encode!(data), last_citation(data)}
      {:error, reason} -> {Jason.encode!(%{error: to_string(reason)}), 0}
    end
  rescue
    exception ->
      Logger.error("Equuleus.Chat.Agent: tool #{name} raised: #{Exception.message(exception)}")
      {Jason.encode!(%{error: "Tool #{name} failed: #{Exception.message(exception)}"}), 0}
  catch
    kind, reason ->
      Logger.error("Equuleus.Chat.Agent: tool #{name} failed: #{inspect({kind, reason})}")
      {Jason.encode!(%{error: "Tool #{name} failed unexpectedly"}), 0}
  end

  defp last_citation(%{sources: sources}) when is_list(sources) do
    sources
    |> Enum.map(&Map.get(&1, :source))
    |> Enum.filter(&is_integer/1)
    |> Enum.max(fn -> 0 end)
  end

  defp last_citation(_data), do: 0

  defp citation_offset(messages) do
    messages
    |> Chat.collect_citations()
    |> Map.keys()
    |> Enum.filter(&is_integer/1)
    |> Enum.max(fn -> 0 end)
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

  # Providers reject histories with a tool_use lacking its tool_result (or
  # vice versa), or that open with a non-user turn, so the rebuilt history
  # is repaired and trimmed in whole units that keep those invariants.
  defp build_history(messages) do
    messages
    |> group_into_units()
    |> trim_to_context_budget()
    |> Enum.drop_while(fn [first | _] -> first.role != :user end)
    |> Enum.concat()
  end

  # The current turn (from the latest user message on) is always kept;
  # older units are added newest-first until the budget runs out.
  defp trim_to_context_budget(units) do
    {older, current} = split_at_last_user_unit(units)
    current_cost = units_cost(current)

    {kept_older, _cost} =
      older
      |> Enum.reverse()
      |> Enum.reduce_while({[], current_cost}, fn unit, {acc, cost} ->
        added = unit_cost(unit)

        if cost + added > @context_token_budget,
          do: {:halt, {acc, cost}},
          else: {:cont, {[unit | acc], cost + added}}
      end)

    kept_older ++ current
  end

  defp split_at_last_user_unit(units) do
    case Enum.find_index(Enum.reverse(units), fn [first | _] -> first.role == :user end) do
      nil -> {[], units}
      index_from_end -> Enum.split(units, length(units) - 1 - index_from_end)
    end
  end

  defp units_cost(units), do: units |> Enum.map(&unit_cost/1) |> Enum.sum()

  defp unit_cost(unit), do: unit |> Enum.map(&message_token_cost/1) |> Enum.sum()

  # `input_tokens` is the whole prompt of that turn (all prior history), so
  # it must never be summed. A message costs roughly what it adds: its
  # content and blocks (chars/4), or its generated `output_tokens` when that
  # is larger (e.g. thinking). Block text is measured directly; only nested
  # values (small tool_use `input` maps) are JSON-encoded to size them.
  defp message_token_cost(message) do
    blocks_chars = Enum.reduce(message.content_blocks || [], 0, &(block_chars(&1) + &2))
    chars = byte_size(message.content || "") + blocks_chars
    max(message.output_tokens || 0, div(chars, 4) + 1)
  end

  defp block_chars(block) when is_map(block),
    do: Enum.reduce(block, 0, fn {_key, value}, sum -> sum + value_chars(value) end)

  defp block_chars(_block), do: 0

  defp value_chars(value) when is_binary(value), do: byte_size(value)

  defp value_chars(value) when is_map(value) or is_list(value),
    do: byte_size(Jason.encode!(value))

  defp value_chars(_value), do: 0

  defp group_into_units([]), do: []

  # A tool result not preceded by its assistant tool_use turn can't be
  # sent on its own.
  defp group_into_units([%{role: :tool} | rest]), do: group_into_units(rest)

  defp group_into_units([%{role: :assistant} = assistant | rest]) do
    case Shared.tool_use_blocks(assistant) do
      # An empty turn (e.g. a stream that failed before any text) is
      # rejected by providers that require non-empty assistant content.
      [] when assistant.content in [nil, ""] ->
        group_into_units(rest)

      [] ->
        [[assistant] | group_into_units(rest)]

      tool_uses ->
        {results, rest} = Enum.split_while(rest, &(&1.role == :tool))
        paired = pair_tool_results(tool_uses, results)
        [backfill_legacy_ids(assistant, tool_uses, paired) | group_into_units(rest)]
    end
  end

  defp group_into_units([message | rest]), do: [[message] | group_into_units(rest)]

  # One result per tool_use, in call order. Rows persisted before ids were
  # generated for Ollama/Gemini calls have `nil` ids, so those pair
  # positionally. Results matching no tool_use are dropped; a tool_use
  # without a result (its execution crashed or couldn't be persisted) gets a
  # synthesized error.
  defp pair_tool_results(tool_uses, results) do
    {paired, _unmatched} =
      Enum.map_reduce(tool_uses, results, fn tool_use, remaining ->
        case Enum.find_index(remaining, &(result_tool_use_id(&1) == tool_use["id"])) do
          nil -> {missing_tool_result(tool_use), remaining}
          index -> List.pop_at(remaining, index)
        end
      end)

    paired
  end

  # Gives legacy `nil`-id tool_uses (and their paired results) a stable id
  # derived from the message, so the history replays on backends that
  # require ids. `paired` holds one result per tool_use, in call order.
  defp backfill_legacy_ids(assistant, tool_uses, paired) do
    if Enum.any?(tool_uses, &is_nil(&1["id"])) do
      ids =
        tool_uses
        |> Enum.with_index()
        |> Enum.map(fn {tool_use, index} ->
          tool_use["id"] || "call_legacy_#{assistant.id}_#{index}"
        end)

      {blocks, []} =
        Enum.map_reduce(assistant.content_blocks, ids, fn
          %{"type" => "tool_use"} = block, [id | ids] -> {Map.put(block, "id", id), ids}
          block, ids -> {block, ids}
        end)

      results = Enum.zip_with(paired, ids, &put_tool_use_id/2)
      [%{assistant | content_blocks: blocks} | results]
    else
      [assistant | paired]
    end
  end

  defp put_tool_use_id(%{content_blocks: [block | rest]} = result, id),
    do: %{result | content_blocks: [Map.put(block, "tool_use_id", id) | rest]}

  defp result_tool_use_id(%{content_blocks: [%{"type" => "tool_result"} = block | _]}),
    do: block["tool_use_id"]

  defp result_tool_use_id(_message), do: :no_tool_result

  defp missing_tool_result(tool_use) do
    %Message{
      role: :tool,
      content_blocks: [
        %{
          "type" => "tool_result",
          "tool_use_id" => tool_use["id"],
          "name" => tool_use["name"],
          "content" => Jason.encode!(%{error: "The tool did not return a result."})
        }
      ]
    }
  end
end
