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
    * `{:agent_error, ref, reason}` — aborted (backend error, or
      `:max_iterations_reached`)
  """

  alias Equuleus.Chat
  alias Equuleus.Chat.Tools
  alias Equuleus.LLM

  @max_iterations 8
  @stream_timeout :timer.minutes(2)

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

  @doc "Starts the agent loop for `conversation` in a detached task, returning `{:ok, ref}` immediately."
  def run(conversation, pid) do
    ref = make_ref()

    Task.start(fn -> loop(conversation, ref, pid, 0) end)

    {:ok, ref}
  end

  defp loop(conversation, ref, pid, iteration) when iteration < @max_iterations do
    messages = build_messages(conversation)
    tools = backend_tool_defs(conversation.backend)
    opts = [model: conversation.model, system: system_prompt(conversation)]

    case LLM.stream_chat(conversation.backend, messages, tools, opts, self()) do
      {:ok, stream_ref} ->
        case await_stream(stream_ref, ref, iteration, pid) do
          {:ok, response} -> handle_turn(conversation, response, ref, pid, iteration)
          {:error, reason} -> send(pid, {:agent_error, ref, reason})
        end

      {:error, reason} ->
        send(pid, {:agent_error, ref, reason})
    end
  end

  defp loop(_conversation, ref, pid, _iteration) do
    send(pid, {:agent_error, ref, :max_iterations_reached})
  end

  defp await_stream(stream_ref, ref, iteration, pid) do
    receive do
      {:llm_stream_delta, ^stream_ref, text} ->
        send(pid, {:agent_turn_delta, ref, iteration, text})
        await_stream(stream_ref, ref, iteration, pid)

      {:llm_stream_end, ^stream_ref, response} ->
        {:ok, response}

      {:llm_stream_error, ^stream_ref, reason} ->
        {:error, reason}
    after
      @stream_timeout -> {:error, :timeout}
    end
  end

  defp handle_turn(conversation, %{stop_reason: :tool_use} = response, ref, pid, iteration) do
    {:ok, message} = persist_assistant_turn(conversation, response)
    send(pid, {:agent_turn_result, ref, iteration, message, response.tool_calls})

    run_tools(conversation, response.tool_calls)
    loop(conversation, ref, pid, iteration + 1)
  end

  defp handle_turn(conversation, response, ref, pid, iteration) do
    {:ok, message} = persist_assistant_turn(conversation, response)
    send(pid, {:agent_turn_result, ref, iteration, message, []})
    Chat.touch_conversation(conversation)
    send(pid, {:agent_done, ref})
  end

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

      {:ok, _message} =
        Chat.create_message(conversation.id, %{
          role: :tool,
          content_blocks: [
            %{"type" => "tool_result", "tool_use_id" => id, "name" => name, "content" => result}
          ]
        })
    end)
  end

  defp system_prompt(conversation), do: conversation.system_prompt_override || @system_prompt

  defp build_messages(conversation) do
    conversation.id
    |> Chat.list_messages()
    |> Enum.map(&to_backend_message(&1, conversation.backend))
  end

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

  defp to_backend_message(%{role: :tool} = message, "anthropic") do
    [block] = message.content_blocks

    %{
      role: "user",
      content: [
        %{type: "tool_result", tool_use_id: block["tool_use_id"], content: block["content"]}
      ]
    }
  end

  defp to_backend_message(%{role: :tool} = message, "ollama") do
    [block] = message.content_blocks
    %{role: "tool", content: block["content"]}
  end

  defp text_block(nil), do: nil
  defp text_block(""), do: nil
  defp text_block(text), do: %{type: "text", text: text}

  defp anthropic_tool_use(block),
    do: %{type: "tool_use", id: block["id"], name: block["name"], input: block["input"]}

  defp ollama_tool_call(block),
    do: %{function: %{name: block["name"], arguments: block["input"]}}

  defp backend_tool_defs("anthropic") do
    Enum.map(Tools.definitions(), fn t ->
      %{name: t.name, description: t.description, input_schema: t.parameters}
    end)
  end

  defp backend_tool_defs("ollama") do
    Enum.map(Tools.definitions(), fn t ->
      %{
        type: "function",
        function: %{name: t.name, description: t.description, parameters: t.parameters}
      }
    end)
  end
end
