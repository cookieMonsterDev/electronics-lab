defmodule Equuleus.LLM.Backend.Gemini do
  @moduledoc """
  Chat and embeddings backend for the Google Gemini API (raw HTTP via `Req`
  — mirrors `Equuleus.LLM.Backend.Anthropic`'s structure).

  Configured under `config :equuleus, Equuleus.LLM.Backend.Gemini` with
  `:base_url`, `:chat_model`, `:embed_model`, `:api_key` (from
  `GEMINI_API_KEY`, never checked into the repo — Google's Gemini
  Developer API docs and SDKs treat this as the primary env var; the more
  generic `GOOGLE_API_KEY` also works with some SDKs but is ambiguous with
  other Google Cloud APIs, so this app only recognizes `GEMINI_API_KEY`),
  and optional `:req_options` (merged into every request; used in tests to
  inject a `Req.Test` plug).

  Uses `models/{model}:generateContent` for chat, `:streamGenerateContent`
  (with `?alt=sse`) for streaming, and `:batchEmbedContents` for
  embeddings. Auth is a `x-goog-api-key` header rather than a bearer token.
  """

  @behaviour Equuleus.LLM.Backend

  alias Equuleus.LLM.StreamParser

  @impl true
  def chat(messages, opts \\ []) do
    case api_key(opts) do
      nil ->
        {:error, :missing_api_key}

      api_key ->
        opts
        |> request(api_key)
        |> Req.post(
          url: "/models/#{model(opts)}:generateContent",
          json: build_body(messages, opts)
        )
        |> handle_chat_response()
    end
  end

  @impl true
  def stream_chat(messages, tools, opts, pid) do
    case api_key(opts) do
      nil ->
        {:error, :missing_api_key}

      api_key ->
        body = build_body(messages, Keyword.put(opts, :tools, tools))
        req = request(opts, api_key)
        ref = make_ref()

        {:ok, task_pid} =
          Task.Supervisor.start_child(Equuleus.TaskSupervisor, fn ->
            run_stream(req, model(opts), body, pid, ref)
          end)

        {:ok, ref, task_pid}
    end
  end

  @impl true
  def embed(texts, opts \\ []) do
    case api_key(opts) do
      nil ->
        {:error, :missing_api_key}

      api_key ->
        model = embed_model(opts)

        body = %{
          requests:
            Enum.map(texts, fn text ->
              %{model: "models/#{model}", content: %{parts: [%{text: text}]}}
            end)
        }

        opts
        |> request(api_key)
        |> Req.post(url: "/models/#{model}:batchEmbedContents", json: body)
        |> handle_embed_response()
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
    message = %{role: "user", parts: [%{text: "ping"}]}

    case chat([message], Keyword.put_new(opts, :max_tokens, 1)) do
      {:ok, _response} -> {:ok, %{}}
      {:error, reason} -> {:error, reason}
    end
  end

  defp run_stream(req, model, body, pid, ref) do
    StreamParser.run(
      req,
      [url: "/models/#{model}:streamGenerateContent", params: [alt: "sse"], json: body],
      pid,
      ref,
      stream_state(),
      fn chunk, state -> process_sse_chunk(chunk, state, pid, ref) end,
      fn state -> flush_trailing_event(state, pid, ref) end,
      &finalize_stream/1
    )
  end

  defp stream_state,
    do: %{
      buffer: "",
      content: "",
      tool_calls: [],
      finish_reason: nil,
      input_tokens: nil,
      output_tokens: nil
    }

  defp process_sse_chunk(chunk, state, pid, ref) do
    {events, rest} = StreamParser.split_buffer(state.buffer <> chunk, "\n\n")

    Enum.reduce_while(events, {:ok, %{state | buffer: rest}}, fn event, {:ok, acc} ->
      case apply_sse_event(event, acc, pid, ref) do
        {:error, _reason} = error -> {:halt, error}
        new_state -> {:cont, {:ok, new_state}}
      end
    end)
    |> case do
      {:ok, state} -> state
      {:error, _reason} = error -> error
    end
  end

  # The last event of a stream isn't always terminated by a trailing blank
  # line (a single Req.Test chunk, or a real connection that closes right
  # after the final write), so whatever's left in the buffer once the
  # response ends still needs to be parsed as one final event.
  defp flush_trailing_event(state, pid, ref), do: apply_sse_event(state.buffer, state, pid, ref)

  defp apply_sse_event(event_text, state, pid, ref) do
    case extract_event_data(event_text) do
      nil ->
        state

      json ->
        case Jason.decode(json) do
          {:ok, decoded} -> apply_event(decoded, state, pid, ref)
          {:error, reason} -> {:error, {:decode_error, reason}}
        end
    end
  end

  defp extract_event_data(event_text) do
    data_lines =
      event_text
      |> String.split("\n")
      |> Enum.filter(&String.starts_with?(&1, "data:"))
      |> Enum.map(&(&1 |> String.trim_leading("data:") |> String.trim()))

    case data_lines do
      [] -> nil
      lines -> Enum.join(lines, "")
    end
  end

  defp apply_event(%{"candidates" => [candidate | _]} = event, state, pid, ref) do
    parts = get_in(candidate, ["content", "parts"]) || []
    state = Enum.reduce(parts, state, &apply_part(&1, &2, pid, ref))
    state = %{state | finish_reason: candidate["finishReason"] || state.finish_reason}
    apply_usage(event["usageMetadata"], state)
  end

  defp apply_event(event, state, _pid, _ref), do: apply_usage(event["usageMetadata"], state)

  defp apply_usage(nil, state), do: state

  defp apply_usage(usage, state),
    do: %{
      state
      | input_tokens: usage["promptTokenCount"] || state.input_tokens,
        output_tokens: usage["candidatesTokenCount"] || state.output_tokens
    }

  defp apply_part(%{"text" => text}, state, pid, ref) when is_binary(text) and text != "" do
    send(pid, {:llm_stream_delta, ref, text})
    %{state | content: state.content <> text}
  end

  defp apply_part(%{"functionCall" => %{"name" => name} = call}, state, _pid, _ref) do
    %{
      state
      | tool_calls: state.tool_calls ++ [%{id: nil, name: name, input: call["args"] || %{}}]
    }
  end

  defp apply_part(_part, state, _pid, _ref), do: state

  defp finalize_stream(state) do
    %{
      content: if(state.content == "", do: nil, else: state.content),
      tool_calls: state.tool_calls,
      stop_reason: normalize_stop_reason(state.finish_reason, state.tool_calls),
      input_tokens: state.input_tokens,
      output_tokens: state.output_tokens
    }
  end

  defp build_body(messages, opts) do
    %{contents: messages}
    |> maybe_put_system(opts[:system])
    |> maybe_put_tools(opts[:tools])
    |> maybe_put_generation_config(opts[:max_tokens])
  end

  defp maybe_put_system(body, nil), do: body

  defp maybe_put_system(body, system),
    do: Map.put(body, :systemInstruction, %{parts: [%{text: system}]})

  defp maybe_put_tools(body, tools) when tools in [nil, []], do: body
  defp maybe_put_tools(body, tools), do: Map.put(body, :tools, tools)

  defp maybe_put_generation_config(body, nil), do: body

  defp maybe_put_generation_config(body, max_tokens),
    do: Map.put(body, :generationConfig, %{maxOutputTokens: max_tokens})

  defp handle_chat_response({:ok, %Req.Response{status: 200, body: body}}) do
    {:ok, normalize_chat(body)}
  end

  defp handle_chat_response({:ok, %Req.Response{status: status, body: body}}) do
    {:error, {:http_error, status, body}}
  end

  defp handle_chat_response({:error, reason}), do: {:error, reason}

  defp normalize_chat(%{"candidates" => [candidate | _]} = body) do
    parts = get_in(candidate, ["content", "parts"]) || []
    tool_calls = extract_tool_calls(parts)
    usage = body["usageMetadata"] || %{}

    %{
      content: extract_text(parts),
      tool_calls: tool_calls,
      stop_reason: normalize_stop_reason(candidate["finishReason"], tool_calls),
      input_tokens: usage["promptTokenCount"],
      output_tokens: usage["candidatesTokenCount"]
    }
  end

  # A response blocked before generating any candidate (e.g. a prompt-level
  # safety block) has no `"candidates"` key at all.
  defp normalize_chat(body) do
    %{
      content: nil,
      tool_calls: [],
      stop_reason: :refusal,
      input_tokens: get_in(body, ["usageMetadata", "promptTokenCount"]),
      output_tokens: nil
    }
  end

  defp extract_text(parts) do
    case Enum.filter(parts, &Map.has_key?(&1, "text")) do
      [] -> nil
      blocks -> Enum.map_join(blocks, "", & &1["text"])
    end
  end

  defp extract_tool_calls(parts) do
    parts
    |> Enum.filter(&Map.has_key?(&1, "functionCall"))
    |> Enum.map(fn %{"functionCall" => %{"name" => name} = call} ->
      %{id: nil, name: name, input: call["args"] || %{}}
    end)
  end

  # `finishReason` doesn't distinguish a tool call from a normal
  # completion (both come back as "STOP") — whether `tool_calls` came back
  # non-empty is what actually tells them apart.
  defp normalize_stop_reason(_finish_reason, [_ | _]), do: :tool_use
  defp normalize_stop_reason("STOP", []), do: :end_turn
  defp normalize_stop_reason("MAX_TOKENS", _tool_calls), do: :max_tokens

  defp normalize_stop_reason(reason, _tool_calls)
       when reason in ["SAFETY", "RECITATION", "BLOCKLIST", "PROHIBITED_CONTENT", "SPII"],
       do: :refusal

  defp normalize_stop_reason(_other, _tool_calls), do: :error

  defp handle_embed_response(
         {:ok, %Req.Response{status: 200, body: %{"embeddings" => embeddings}}}
       ) do
    {:ok, Enum.map(embeddings, & &1["values"])}
  end

  defp handle_embed_response({:ok, %Req.Response{status: status, body: body}}) do
    {:error, {:http_error, status, body}}
  end

  defp handle_embed_response({:error, reason}), do: {:error, reason}

  defp request(opts, api_key) do
    Req.new(
      [
        base_url: base_url(opts),
        headers: [{"x-goog-api-key", api_key}]
      ] ++ req_options(opts)
    )
  end

  defp base_url(opts),
    do: Keyword.get(opts, :base_url, Equuleus.Config.fetch!(__MODULE__, :base_url))

  defp model(opts), do: Keyword.get(opts, :model, Equuleus.Config.fetch!(__MODULE__, :chat_model))

  defp embed_model(opts),
    do: Keyword.get(opts, :embed_model, Equuleus.Config.fetch!(__MODULE__, :embed_model))

  defp api_key(opts), do: Keyword.get(opts, :api_key, Equuleus.Config.get(__MODULE__, :api_key))

  defp req_options(opts), do: Equuleus.Config.req_options(__MODULE__, opts)
end
