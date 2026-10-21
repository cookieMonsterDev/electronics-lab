defmodule Equuleus.LLM.Backend.OpenAI do
  @moduledoc """
  Chat and embeddings backend for the OpenAI API (raw HTTP via `Req` —
  mirrors `Equuleus.LLM.Backend.Anthropic`'s structure).

  Configured under `config :equuleus, Equuleus.LLM.Backend.OpenAI` with
  `:base_url`, `:chat_model`, `:embed_model`, `:api_key` (from
  `OPENAI_API_KEY`, never checked into the repo), and optional
  `:req_options` (merged into every request; used in tests to inject a
  `Req.Test` plug).

  Uses the Chat Completions API (`/v1/chat/completions`), not the newer
  Responses API — Chat Completions is the stable, still-supported surface
  and matches the message-history shape `Equuleus.Chat.Agent` already
  builds for every backend.
  """

  @behaviour Equuleus.LLM.Backend

  alias Equuleus.LLM.Backend.Shared
  alias Equuleus.LLM.StreamParser

  @impl true
  def chat(messages, opts \\ []) do
    with {:ok, api_key} <- Shared.require_api_key(__MODULE__, opts),
         {:ok, model} <- Shared.chat_model(__MODULE__, opts),
         {:ok, req} <- request(opts, api_key) do
      req
      |> Req.post(url: "/chat/completions", json: build_body(messages, opts, model))
      |> Shared.handle_chat_response(&normalize_chat/1)
    end
  end

  @impl true
  def stream_chat(messages, tools, opts, pid) do
    with {:ok, api_key} <- Shared.require_api_key(__MODULE__, opts),
         {:ok, model} <- Shared.chat_model(__MODULE__, opts),
         {:ok, req} <- request(opts, api_key) do
      body =
        messages
        |> build_body(Keyword.put(opts, :tools, tools), model)
        |> Map.merge(%{stream: true, stream_options: %{include_usage: true}})

      StreamParser.start_stream_task(fn ref -> run_stream(req, body, pid, ref) end)
    end
  end

  @impl true
  def encode_messages(messages), do: Enum.map(messages, &encode_message/1)

  defp encode_message(%{role: :user} = message),
    do: %{role: "user", content: message.content || ""}

  defp encode_message(%{role: :assistant} = message) do
    base = %{role: "assistant", content: message.content}

    case Shared.tool_use_blocks(message) do
      [] -> base
      blocks -> Map.put(base, :tool_calls, Enum.map(blocks, &encode_tool_call/1))
    end
  end

  defp encode_message(%{role: :tool} = message) do
    block = Shared.tool_result_block(message)
    %{role: "tool", tool_call_id: block["tool_use_id"], content: block["content"]}
  end

  # OpenAI wants tool call arguments as a JSON *string* (unlike Ollama's and
  # Gemini's native objects), and the call's `id` echoed back so the
  # result's `tool_call_id` can reference it.
  defp encode_tool_call(block) do
    %{
      id: block["id"],
      type: "function",
      function: %{name: block["name"], arguments: Jason.encode!(block["input"] || %{})}
    }
  end

  @impl true
  def encode_tools(tools), do: Shared.function_tools(tools)

  @impl true
  def embed(texts, opts \\ []) do
    with {:ok, api_key} <- Shared.require_api_key(__MODULE__, opts),
         {:ok, embed_model} <- Shared.embed_model(__MODULE__, opts),
         {:ok, req} <- request(opts, api_key) do
      body = %{model: embed_model, input: texts}

      req
      |> Req.post(url: "/embeddings", json: body)
      |> Shared.handle_embed_response(&extract_embeddings/1)
    end
  end

  @impl true
  def config_spec do
    [
      %{key: :api_key, type: :secret, label: "API Key", required: true},
      %{key: :base_url, type: :string, label: "Base URL", required: false},
      %{key: :chat_model, type: :string, label: "Chat model", required: true},
      %{key: :embed_model, type: :string, label: "Embedding model", required: true}
    ]
  end

  @impl true
  def capabilities, do: [:chat, :streaming, :embeddings, :tools]

  @impl true
  def test_connection(opts \\ []) do
    Shared.test_chat_connection(__MODULE__, opts, %{role: "user", content: "ping"})
  end

  defp run_stream(req, body, pid, ref) do
    StreamParser.run(
      req,
      [url: "/chat/completions", json: body],
      pid,
      ref,
      stream_state(),
      fn chunk, state ->
        StreamParser.process_sse_chunk(chunk, state, pid, ref, &apply_event/4)
      end,
      fn state -> StreamParser.flush_trailing_sse_event(state, pid, ref, &apply_event/4) end,
      &finalize_stream/1
    )
  end

  defp stream_state,
    do: %{
      buffer: "",
      content: "",
      tool_calls: %{},
      order: [],
      finish_reason: nil,
      input_tokens: nil,
      output_tokens: nil
    }

  defp apply_event(%{"choices" => [choice | _]} = event, state, pid, ref) do
    state = apply_delta(choice["delta"] || %{}, state, pid, ref)
    state = %{state | finish_reason: choice["finish_reason"] || state.finish_reason}
    apply_usage(event["usage"], state)
  end

  # e.g. a rate-limit or server error mid-stream, after the 200 status was sent.
  defp apply_event(%{"error" => _} = event, _state, _pid, _ref),
    do: {:error, {:provider_error, event}}

  defp apply_event(event, state, _pid, _ref), do: apply_usage(event["usage"], state)

  defp apply_usage(nil, state), do: state

  defp apply_usage(usage, state),
    do: %{
      state
      | input_tokens: usage["prompt_tokens"] || state.input_tokens,
        output_tokens: usage["completion_tokens"] || state.output_tokens
    }

  defp apply_delta(%{"content" => text}, state, pid, ref) when is_binary(text) and text != "" do
    send(pid, {:llm_stream_delta, ref, text})
    %{state | content: state.content <> text}
  end

  defp apply_delta(%{"tool_calls" => calls}, state, _pid, _ref) when is_list(calls) do
    Enum.reduce(calls, state, &apply_tool_call_delta/2)
  end

  defp apply_delta(_delta, state, _pid, _ref), do: state

  defp apply_tool_call_delta(%{"index" => index} = call, state) do
    existing = Map.get(state.tool_calls, index, %{id: nil, name: nil, arguments: ""})
    function = call["function"] || %{}

    updated = %{
      existing
      | id: call["id"] || existing.id,
        name: function["name"] || existing.name,
        arguments: existing.arguments <> (function["arguments"] || "")
    }

    order = if index in state.order, do: state.order, else: state.order ++ [index]
    %{state | tool_calls: Map.put(state.tool_calls, index, updated), order: order}
  end

  defp finalize_stream(state) do
    case finalize_tool_calls(state) do
      {:error, _reason} = error ->
        error

      tool_calls ->
        %{
          content: if(state.content == "", do: nil, else: state.content),
          tool_calls: tool_calls,
          thinking_blocks: [],
          stop_reason: normalize_stop_reason(state.finish_reason, tool_calls),
          input_tokens: state.input_tokens,
          output_tokens: state.output_tokens
        }
    end
  end

  defp finalize_tool_calls(state) do
    state.order
    |> Enum.reduce_while([], fn index, acc ->
      %{id: id, name: name, arguments: arguments} = Map.fetch!(state.tool_calls, index)

      case StreamParser.decode_tool_json(arguments) do
        {:ok, input} -> {:cont, [%{id: id, name: name, input: input} | acc]}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
    |> case do
      {:error, _reason} = error -> error
      tool_calls -> Enum.reverse(tool_calls)
    end
  end

  defp build_body(messages, opts, model) do
    %{model: model, messages: messages}
    |> maybe_put_max_tokens(opts[:max_tokens])
    |> Shared.maybe_put_tools(opts[:tools])
  end

  defp maybe_put_max_tokens(body, nil), do: body

  defp maybe_put_max_tokens(body, max_tokens),
    do: Map.put(body, :max_completion_tokens, max_tokens)

  defp normalize_chat(%{"choices" => [choice | _], "usage" => usage}) do
    message = choice["message"] || %{}

    case normalize_tool_calls(message["tool_calls"]) do
      {:error, _reason} = error ->
        error

      tool_calls ->
        %{
          content: message["content"],
          tool_calls: tool_calls,
          thinking_blocks: [],
          stop_reason: normalize_stop_reason(choice["finish_reason"], tool_calls),
          input_tokens: usage["prompt_tokens"],
          output_tokens: usage["completion_tokens"]
        }
    end
  end

  defp normalize_chat(body), do: Shared.unexpected_response(body)

  defp normalize_tool_calls(nil), do: []

  defp normalize_tool_calls(calls) do
    calls
    |> Enum.reduce_while([], fn %{"id" => id, "function" => function}, acc ->
      case StreamParser.decode_tool_json(function["arguments"] || "") do
        {:ok, input} -> {:cont, [%{id: id, name: function["name"], input: input} | acc]}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
    |> case do
      {:error, _reason} = error -> error
      tool_calls -> Enum.reverse(tool_calls)
    end
  end

  # `finish_reason` alone can't tell tool calls apart from a normal
  # completion until the model actually emits them, so — like Ollama —
  # whether `tool_calls` came back non-empty wins over the raw reason.
  defp normalize_stop_reason(finish_reason, tool_calls) do
    Shared.stop_reason(tool_calls, finish_reason, &map_finish_reason/1)
  end

  defp map_finish_reason("stop"), do: :end_turn
  defp map_finish_reason("length"), do: :max_tokens
  defp map_finish_reason("content_filter"), do: :refusal
  defp map_finish_reason(_other), do: :error

  defp extract_embeddings(%{"data" => data}) do
    embeddings =
      data
      |> Enum.sort_by(& &1["index"])
      |> Enum.map(& &1["embedding"])

    {:ok, embeddings}
  end

  defp extract_embeddings(_body), do: :error

  defp request(opts, api_key) do
    Shared.new_request(__MODULE__, opts, headers: [{"authorization", "Bearer #{api_key}"}])
  end
end
