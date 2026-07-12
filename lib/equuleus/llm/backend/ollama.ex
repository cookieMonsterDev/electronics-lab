defmodule Equuleus.LLM.Backend.Ollama do
  @moduledoc """
  Chat and embeddings backend for a local Ollama server.

  Configured under `config :equuleus, Equuleus.LLM.Backend.Ollama` with
  `:base_url`, `:chat_model`, `:embed_model`, and optional `:req_options`
  (merged into every request; used in tests to inject a `Req.Test` plug).
  """

  @behaviour Equuleus.LLM.Backend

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
    ref = make_ref()

    Task.start(fn -> run_stream(req, body, pid, ref) end)

    {:ok, ref}
  end

  defp run_stream(req, body, pid, ref) do
    case Req.post(req, url: "/api/chat", json: body, into: :self) do
      {:ok, %Req.Response{status: 200} = response} ->
        final_state =
          response.body
          |> Enum.reduce(stream_state(), fn chunk, state ->
            process_ndjson_chunk(chunk, state, pid, ref)
          end)
          |> flush_trailing_line(pid, ref)

        send(pid, {:llm_stream_end, ref, finalize_stream(final_state)})

      {:ok, %Req.Response{status: status} = response} ->
        send(pid, {:llm_stream_error, ref, {:http_error, status, drain(response.body)}})

      {:error, reason} ->
        send(pid, {:llm_stream_error, ref, reason})
    end
  rescue
    exception -> send(pid, {:llm_stream_error, ref, {:exception, exception}})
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
    {lines, rest} = split_lines(state.buffer <> chunk)
    Enum.reduce(lines, %{state | buffer: rest}, &apply_ndjson_line(&1, &2, pid, ref))
  end

  defp split_lines(buffer) do
    parts = String.split(buffer, "\n")
    {complete, [rest]} = Enum.split(parts, -1)
    {complete, rest}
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
    %{state | tool_calls: state.tool_calls ++ normalize_tool_calls(calls)}
  end

  defp apply_tool_calls(_message, state), do: state

  defp finalize_stream(state) do
    %{
      content: if(state.content == "", do: nil, else: state.content),
      tool_calls: state.tool_calls,
      stop_reason: normalize_stop_reason(state.tool_calls, state.done_reason),
      input_tokens: state.input_tokens,
      output_tokens: state.output_tokens
    }
  end

  defp drain(async) do
    body = Enum.reduce(async, "", fn chunk, acc -> acc <> chunk end)

    case Jason.decode(body) do
      {:ok, decoded} -> decoded
      {:error, _} -> body
    end
  end

  @impl true
  def embed(texts, opts \\ []) do
    body = %{model: embed_model(opts), input: texts}

    opts
    |> request()
    |> Req.post(url: "/api/embed", json: body)
    |> handle_embed_response()
  end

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
  # generate anything, which can comfortably exceed Req's default
  # receive_timeout — so give chat/streaming requests a generous ceiling.
  @receive_timeout :timer.minutes(2)

  defp request(opts) do
    Req.new([base_url: base_url(opts), receive_timeout: @receive_timeout] ++ req_options(opts))
  end

  defp base_url(opts), do: Keyword.get(opts, :base_url, Keyword.fetch!(config(), :base_url))
  defp model(opts), do: Keyword.get(opts, :model, Keyword.fetch!(config(), :chat_model))

  defp embed_model(opts),
    do: Keyword.get(opts, :embed_model, Keyword.fetch!(config(), :embed_model))

  defp req_options(opts),
    do: Keyword.get(opts, :req_options, Keyword.get(config(), :req_options, []))

  defp config, do: Application.get_env(:equuleus, __MODULE__, [])
end
