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

  alias Equuleus.LLM.Backend.Shared
  alias Equuleus.LLM.StreamParser

  @impl true
  def chat(messages, opts \\ []) do
    with {:ok, api_key} <- Shared.require_api_key(__MODULE__, opts),
         {:ok, model} <- Shared.chat_model(__MODULE__, opts),
         {:ok, req} <- request(opts, api_key) do
      req
      |> Req.post(url: "/models/#{model}:generateContent", json: build_body(messages, opts))
      |> Shared.handle_chat_response(&normalize_chat/1)
    end
  end

  @impl true
  def stream_chat(messages, tools, opts, pid) do
    with {:ok, api_key} <- Shared.require_api_key(__MODULE__, opts),
         {:ok, model} <- Shared.chat_model(__MODULE__, opts),
         {:ok, req} <- request(opts, api_key) do
      body = build_body(messages, Keyword.put(opts, :tools, tools))
      StreamParser.start_stream_task(fn ref -> run_stream(req, model, body, pid, ref) end)
    end
  end

  @impl true
  def embed(texts, opts \\ []) do
    with {:ok, api_key} <- Shared.require_api_key(__MODULE__, opts),
         {:ok, model} <- Shared.embed_model(__MODULE__, opts),
         {:ok, req} <- request(opts, api_key) do
      body = %{
        requests:
          Enum.map(texts, fn text ->
            %{model: "models/#{model}", content: %{parts: [%{text: text}]}}
          end)
      }

      req
      |> Req.post(url: "/models/#{model}:batchEmbedContents", json: body)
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
    Shared.test_chat_connection(__MODULE__, opts, %{role: "user", parts: [%{text: "ping"}]})
  end

  defp run_stream(req, model, body, pid, ref) do
    StreamParser.run(
      req,
      [url: "/models/#{model}:streamGenerateContent", params: [alt: "sse"], json: body],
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
      tool_calls: [],
      finish_reason: nil,
      input_tokens: nil,
      output_tokens: nil
    }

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
    # Prepended (O(1)) rather than `state.tool_calls ++ [...]` (O(n) per
    # call); `finalize_stream/1` reverses back to arrival order.
    %{
      state
      | tool_calls: [%{id: nil, name: name, input: call["args"] || %{}} | state.tool_calls]
    }
  end

  defp apply_part(_part, state, _pid, _ref), do: state

  defp finalize_stream(state) do
    tool_calls = Enum.reverse(state.tool_calls)

    %{
      content: if(state.content == "", do: nil, else: state.content),
      tool_calls: tool_calls,
      stop_reason: normalize_stop_reason(state.finish_reason, tool_calls),
      input_tokens: state.input_tokens,
      output_tokens: state.output_tokens
    }
  end

  defp build_body(messages, opts) do
    %{contents: messages}
    |> maybe_put_system(opts[:system])
    |> Shared.maybe_put_tools(opts[:tools])
    |> maybe_put_generation_config(opts[:max_tokens])
  end

  defp maybe_put_system(body, nil), do: body

  defp maybe_put_system(body, system),
    do: Map.put(body, :systemInstruction, %{parts: [%{text: system}]})

  defp maybe_put_generation_config(body, nil), do: body

  defp maybe_put_generation_config(body, max_tokens),
    do: Map.put(body, :generationConfig, %{maxOutputTokens: max_tokens})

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
  defp normalize_stop_reason(finish_reason, tool_calls) do
    Shared.stop_reason(tool_calls, finish_reason, &map_finish_reason/1)
  end

  defp map_finish_reason("STOP"), do: :end_turn
  defp map_finish_reason("MAX_TOKENS"), do: :max_tokens

  defp map_finish_reason(reason)
       when reason in ["SAFETY", "RECITATION", "BLOCKLIST", "PROHIBITED_CONTENT", "SPII"],
       do: :refusal

  defp map_finish_reason(_other), do: :error

  defp extract_embeddings(%{"embeddings" => embeddings}) do
    {:ok, Enum.map(embeddings, & &1["values"])}
  end

  defp extract_embeddings(_body), do: :error

  defp request(opts, api_key) do
    Shared.new_request(__MODULE__, opts, headers: [{"x-goog-api-key", api_key}])
  end
end
