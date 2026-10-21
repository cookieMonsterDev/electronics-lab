defmodule Equuleus.LLM.Backend.Ollama do
  @moduledoc """
  Chat and embeddings backend for a local Ollama server.

  Configured under `config :equuleus, Equuleus.LLM.Backend.Ollama` with
  `:base_url`, `:chat_model`, `:embed_model`, and optional `:req_options`
  (merged into every request; used in tests to inject a `Req.Test` plug).
  """

  @behaviour Equuleus.LLM.Backend

  alias Equuleus.HttpUtils
  alias Equuleus.LLM.Backend.Shared
  alias Equuleus.LLM.StreamParser

  @impl true
  def chat(messages, opts \\ []) do
    with {:ok, model} <- Shared.chat_model(__MODULE__, opts),
         {:ok, req} <- Shared.new_request(__MODULE__, opts) do
      body =
        %{model: model, messages: messages, stream: false}
        |> Shared.maybe_put_tools(opts[:tools])

      req
      |> Req.post(url: "/api/chat", json: body)
      |> Shared.handle_chat_response(&normalize_chat/1)
    end
  end

  @impl true
  def stream_chat(messages, tools, opts, pid) do
    with {:ok, model} <- Shared.chat_model(__MODULE__, opts),
         {:ok, req} <- Shared.new_request(__MODULE__, opts) do
      body =
        %{model: model, messages: messages, stream: true}
        |> Shared.maybe_put_tools(tools)

      StreamParser.start_stream_task(fn ref -> run_stream(req, body, pid, ref) end)
    end
  end

  @impl true
  def encode_messages(messages), do: Enum.map(messages, &encode_message/1)

  defp encode_message(%{role: :user} = message),
    do: %{role: "user", content: message.content || ""}

  defp encode_message(%{role: :assistant} = message) do
    base = %{role: "assistant", content: message.content || ""}

    case Shared.tool_use_blocks(message) do
      [] ->
        base

      blocks ->
        tool_calls =
          Enum.map(blocks, &%{function: %{name: &1["name"], arguments: &1["input"]}})

        Map.put(base, :tool_calls, tool_calls)
    end
  end

  defp encode_message(%{role: :tool} = message),
    do: %{role: "tool", content: Shared.tool_result_block(message)["content"]}

  @impl true
  def encode_tools(tools), do: Shared.function_tools(tools)

  defp run_stream(req, body, pid, ref) do
    StreamParser.run(
      req,
      [url: "/api/chat", json: body],
      pid,
      ref,
      stream_state(),
      fn chunk, state -> process_ndjson_chunk(chunk, state, pid, ref) end,
      fn state -> flush_trailing_line(state, pid, ref) end,
      &finalize_stream/1
    )
  end

  defp stream_state,
    do: %{
      buffer: "",
      content: "",
      tool_calls: [],
      done_reason: nil,
      input_tokens: nil,
      output_tokens: nil
    }

  defp process_ndjson_chunk(chunk, state, pid, ref) do
    {lines, rest} = StreamParser.split_buffer(state.buffer <> chunk, "\n")

    Enum.reduce_while(lines, %{state | buffer: rest}, fn line, acc ->
      case apply_ndjson_line(line, acc, pid, ref) do
        {:error, _reason} = error -> {:halt, error}
        new_state -> {:cont, new_state}
      end
    end)
  end

  # The last line of a stream isn't always newline-terminated (a single
  # Req.Test chunk, or a real connection that closes right after the final
  # write), so whatever's left in the buffer once the response ends still
  # needs to be parsed as one final line.
  defp flush_trailing_line(state, pid, ref), do: apply_ndjson_line(state.buffer, state, pid, ref)

  defp apply_ndjson_line("", state, _pid, _ref), do: state

  defp apply_ndjson_line(line, state, pid, ref) do
    case Jason.decode(line) do
      {:ok, decoded} -> apply_ndjson_event(decoded, state, pid, ref)
      {:error, _} -> state
    end
  end

  # Ollama reports failures mid-stream (e.g. the model crashing or running
  # out of memory) as an `{"error": ...}` line after the 200 status.
  defp apply_ndjson_event(%{"error" => _} = event, _state, _pid, _ref),
    do: {:error, {:provider_error, event}}

  defp apply_ndjson_event(event, state, pid, ref) do
    state = apply_content_delta(event["message"], state, pid, ref)
    state = apply_tool_calls(event["message"], state)

    if event["done"] do
      %{
        state
        | done_reason: done_reason(event),
          input_tokens: event["prompt_eval_count"],
          output_tokens: event["eval_count"]
      }
    else
      state
    end
  end

  defp apply_content_delta(%{"content" => content}, state, pid, ref)
       when is_binary(content) and content != "" do
    send(pid, {:llm_stream_delta, ref, content})
    %{state | content: state.content <> content}
  end

  defp apply_content_delta(_message, state, _pid, _ref), do: state

  defp apply_tool_calls(%{"tool_calls" => calls}, state) when is_list(calls) and calls != [] do
    # Prepended (O(1)) rather than `state.tool_calls ++ normalize_tool_calls(calls)`
    # (O(n) per call); `finalize_stream/1` reverses back to arrival order.
    %{state | tool_calls: Enum.reverse(normalize_tool_calls(calls)) ++ state.tool_calls}
  end

  defp apply_tool_calls(_message, state), do: state

  defp finalize_stream(state) do
    tool_calls = Enum.reverse(state.tool_calls)

    %{
      content: if(state.content == "", do: nil, else: state.content),
      tool_calls: tool_calls,
      thinking_blocks: [],
      stop_reason: normalize_stop_reason(tool_calls, state.done_reason),
      input_tokens: state.input_tokens,
      output_tokens: state.output_tokens
    }
  end

  @impl true
  def embed(texts, opts \\ []) do
    with {:ok, embed_model} <- Shared.embed_model(__MODULE__, opts),
         {:ok, req} <- Shared.new_request(__MODULE__, opts) do
      body = %{model: embed_model, input: texts}

      req
      |> Req.post(url: "/api/embed", json: body)
      |> Shared.handle_embed_response(&extract_embeddings/1)
    end
  end

  @impl true
  def config_spec do
    [
      %{key: :base_url, type: :string, label: "Base URL", required: true},
      %{key: :chat_model, type: :string, label: "Chat model", required: true},
      %{key: :embed_model, type: :string, label: "Embedding model", required: true}
    ]
  end

  @impl true
  def capabilities, do: [:chat, :streaming, :embeddings, :tools]

  @impl true
  def test_connection(opts \\ []) do
    case available?(opts) do
      {:ok, models} -> {:ok, %{models: models}}
      {:error, reason} -> {:error, reason}
    end
  end

  # A short receive timeout and no retries, distinct from the settings used
  # for chat/embed requests — this check exists to fail fast (and
  # deterministically) when Ollama isn't running.
  @availability_check_timeout :timer.seconds(3)

  @doc """
  Cheaply checks whether an Ollama server is reachable at `base_url`, via
  `GET /api/tags` (the same endpoint the `ollama` CLI uses to list pulled
  models). Returns `{:ok, models}` with the names of installed models, or
  `{:error, reason}` if the server can't be reached. Intended for a future
  onboarding/settings screen to detect Ollama before relying on it.
  """
  def available?(opts \\ []) do
    with {:ok, req} <-
           Shared.new_request(__MODULE__, opts,
             receive_timeout: @availability_check_timeout,
             retry: false
           ) do
      req
      |> Req.get(url: "/api/tags")
      |> handle_tags_response()
    end
  end

  defp handle_tags_response({:ok, %Req.Response{status: 200, body: %{"models" => models}}}) do
    {:ok, Enum.map(models, & &1["name"])}
  end

  defp handle_tags_response({:ok, %Req.Response{status: status, body: body}}) do
    {:error, {:http_error, status, HttpUtils.truncate_body(body)}}
  end

  defp handle_tags_response({:error, reason}), do: {:error, reason}

  defp normalize_chat(%{"message" => message} = body) do
    tool_calls = normalize_tool_calls(message["tool_calls"])

    %{
      content: message["content"],
      tool_calls: tool_calls,
      thinking_blocks: [],
      stop_reason: normalize_stop_reason(tool_calls, done_reason(body)),
      input_tokens: body["prompt_eval_count"],
      output_tokens: body["eval_count"]
    }
  end

  defp normalize_chat(body), do: Shared.unexpected_response(body)

  defp extract_embeddings(%{"embeddings" => embeddings}), do: {:ok, embeddings}
  defp extract_embeddings(_body), do: :error

  defp normalize_tool_calls(nil), do: []

  defp normalize_tool_calls(calls) do
    Enum.map(calls, fn %{"function" => %{"name" => name, "arguments" => input}} ->
      %{id: nil, name: name, input: input}
    end)
  end

  defp normalize_stop_reason(tool_calls, done_reason) do
    Shared.stop_reason(tool_calls, done_reason, &map_done_reason/1)
  end

  # Older Ollama versions send `done: true` without a `done_reason`; a
  # stream that never sent `done: true` at all was cut off, so its reason
  # stays `nil` and maps to `:error` rather than a clean answer.
  defp done_reason(%{"done_reason" => reason}) when is_binary(reason), do: reason
  defp done_reason(%{"done" => true}), do: "stop"
  defp done_reason(_event), do: nil

  defp map_done_reason(nil), do: :error
  defp map_done_reason("length"), do: :max_tokens
  defp map_done_reason(_done_reason), do: :end_turn
end
