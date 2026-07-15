defmodule Equuleus.LLM.Backend.Ollama do
  @moduledoc """
  Chat and embeddings backend for a local Ollama server.

  Configured under `config :equuleus, Equuleus.LLM.Backend.Ollama` with
  `:base_url`, `:chat_model`, `:embed_model`, and optional `:req_options`
  (merged into every request; used in tests to inject a `Req.Test` plug).
  """

  @behaviour Equuleus.LLM.Backend

  alias Equuleus.LLM.StreamParser

  @impl true
  def chat(messages, opts \\ []) do
    body = %{model: model(opts), messages: messages, stream: false}
    body = maybe_put_tools(body, opts[:tools])

    opts
    |> request()
    |> Req.post(url: "/api/chat", json: body)
    |> handle_chat_response()
  end

  @impl true
  def stream_chat(messages, tools, opts, pid) do
    body = %{model: model(opts), messages: messages, stream: true}
    body = maybe_put_tools(body, tools)
    req = request(opts)
    StreamParser.start_stream_task(fn ref -> run_stream(req, body, pid, ref) end)
  end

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
    Enum.reduce(lines, %{state | buffer: rest}, &apply_ndjson_line(&1, &2, pid, ref))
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

  defp apply_ndjson_event(event, state, pid, ref) do
    state = apply_content_delta(event["message"], state, pid, ref)
    state = apply_tool_calls(event["message"], state)

    if event["done"] do
      %{
        state
        | done_reason: event["done_reason"],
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
      stop_reason: normalize_stop_reason(tool_calls, state.done_reason),
      input_tokens: state.input_tokens,
      output_tokens: state.output_tokens
    }
  end

  @impl true
  def embed(texts, opts \\ []) do
    body = %{model: embed_model(opts), input: texts}

    opts
    |> request()
    |> Req.post(url: "/api/embed", json: body)
    |> handle_embed_response()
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
    opts
    |> request(receive_timeout: @availability_check_timeout, retry: false)
    |> Req.get(url: "/api/tags")
    |> handle_tags_response()
  end

  defp handle_tags_response({:ok, %Req.Response{status: 200, body: %{"models" => models}}}) do
    {:ok, Enum.map(models, & &1["name"])}
  end

  defp handle_tags_response({:ok, %Req.Response{status: status, body: body}}) do
    {:error, {:http_error, status, body}}
  end

  defp handle_tags_response({:error, reason}), do: {:error, reason}

  defp maybe_put_tools(body, tools) when tools in [nil, []], do: body
  defp maybe_put_tools(body, tools), do: Map.put(body, :tools, tools)

  defp handle_chat_response({:ok, %Req.Response{status: 200, body: body}}) do
    {:ok, normalize_chat(body)}
  end

  defp handle_chat_response({:ok, %Req.Response{status: status, body: body}}) do
    {:error, {:http_error, status, body}}
  end

  defp handle_chat_response({:error, reason}), do: {:error, reason}

  defp handle_embed_response(
         {:ok, %Req.Response{status: 200, body: %{"embeddings" => embeddings}}}
       ) do
    {:ok, embeddings}
  end

  defp handle_embed_response({:ok, %Req.Response{status: status, body: body}}) do
    {:error, {:http_error, status, body}}
  end

  defp handle_embed_response({:error, reason}), do: {:error, reason}

  defp normalize_chat(%{"message" => message} = body) do
    tool_calls = normalize_tool_calls(message["tool_calls"])

    %{
      content: message["content"],
      tool_calls: tool_calls,
      stop_reason: normalize_stop_reason(tool_calls, body["done_reason"]),
      input_tokens: body["prompt_eval_count"],
      output_tokens: body["eval_count"]
    }
  end

  defp normalize_tool_calls(nil), do: []

  defp normalize_tool_calls(calls) do
    Enum.map(calls, fn %{"function" => %{"name" => name, "arguments" => input}} ->
      %{id: nil, name: name, input: input}
    end)
  end

  defp normalize_stop_reason([_ | _], _done_reason), do: :tool_use
  defp normalize_stop_reason([], "length"), do: :max_tokens
  defp normalize_stop_reason([], _done_reason), do: :end_turn

  # A local model's first request after Ollama starts (or after it evicts
  # an idle model) has to load the weights into memory before it can
  # generate anything; prompt eval on large tool-result turns can also
  # take several minutes with no bytes on the wire. Keep this in sync
  # with (or above) `Equuleus.Chat.Agent`'s stream timeout so Req doesn't
  # abort first with a less-helpful transport error.
  @receive_timeout :timer.minutes(10)

  defp request(opts, overrides \\ [receive_timeout: @receive_timeout]) do
    Req.new([base_url: base_url(opts)] ++ overrides ++ req_options(opts))
  end

  defp base_url(opts),
    do: Keyword.get(opts, :base_url, Equuleus.Config.fetch!(__MODULE__, :base_url))

  defp model(opts), do: Keyword.get(opts, :model, Equuleus.Config.fetch!(__MODULE__, :chat_model))

  defp embed_model(opts),
    do: Keyword.get(opts, :embed_model, Equuleus.Config.fetch!(__MODULE__, :embed_model))

  defp req_options(opts), do: Equuleus.Config.req_options(__MODULE__, opts)
end
