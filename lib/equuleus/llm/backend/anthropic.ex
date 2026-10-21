defmodule Equuleus.LLM.Backend.Anthropic do
  @moduledoc """
  Chat backend for the Anthropic Messages API (raw HTTP via `Req` — there is
  no official Elixir SDK).

  Configured under `config :equuleus, Equuleus.LLM.Backend.Anthropic` with
  `:base_url`, `:chat_model` (legacy alias `:default_model` still read),
  `:max_tokens`, `:api_key` (from `ANTHROPIC_API_KEY`, never checked into the
  repo), and optional `:req_options` (merged into every request; used in
  tests to inject a `Req.Test` plug).

  Anthropic has no embeddings endpoint, so `embed/2` always errors —
  embeddings come from a local backend instead (see `Equuleus.LLM.Backend.Ollama`).
  """

  @behaviour Equuleus.LLM.Backend

  alias Equuleus.LLM.Backend.Shared
  alias Equuleus.LLM.StreamParser

  @anthropic_version "2023-06-01"
  @default_max_tokens 16_000
  @thinking_block_types ["thinking", "redacted_thinking"]

  @impl true
  def chat(messages, opts \\ []) do
    with {:ok, api_key} <- Shared.require_api_key(__MODULE__, opts),
         {:ok, model} <- Shared.chat_model(__MODULE__, opts),
         {:ok, req} <- request(opts, api_key) do
      req
      |> Req.post(url: "/v1/messages", json: build_body(messages, opts, model))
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
        |> Map.put(:stream, true)

      StreamParser.start_stream_task(fn ref -> run_stream(req, body, pid, ref) end)
    end
  end

  @impl true
  def encode_messages(messages), do: Enum.map(messages, &encode_message/1)

  defp encode_message(%{role: :user} = message),
    do: %{role: "user", content: message.content || ""}

  # Thinking blocks must lead the assistant turn and be replayed unmodified
  # (signature included), or Anthropic rejects the next tool-use iteration.
  defp encode_message(%{role: :assistant} = message) do
    thinking = Enum.filter(message.content_blocks, &(&1["type"] in @thinking_block_types))

    tool_uses =
      Enum.map(Shared.tool_use_blocks(message), fn block ->
        %{type: "tool_use", id: block["id"], name: block["name"], input: block["input"]}
      end)

    %{role: "assistant", content: thinking ++ text_blocks(message.content) ++ tool_uses}
  end

  defp encode_message(%{role: :tool} = message) do
    block = Shared.tool_result_block(message)

    %{
      role: "user",
      content: [
        %{type: "tool_result", tool_use_id: block["tool_use_id"], content: block["content"]}
      ]
    }
  end

  defp text_blocks(text) when text in [nil, ""], do: []
  defp text_blocks(text), do: [%{type: "text", text: text}]

  @impl true
  def encode_tools(tools) do
    Enum.map(tools, &%{name: &1.name, description: &1.description, input_schema: &1.parameters})
  end

  @impl true
  def embed(_texts, _opts \\ []) do
    {:error, :not_supported}
  end

  @impl true
  def config_spec do
    [
      %{key: :api_key, type: :secret, label: "API Key", required: true},
      %{key: :base_url, type: :string, label: "Base URL", required: false},
      %{key: :chat_model, type: :string, label: "Chat model", required: true},
      %{key: :max_tokens, type: :string, label: "Max tokens", required: false}
    ]
  end

  @impl true
  def capabilities, do: [:chat, :streaming, :tools]

  @impl true
  def test_connection(opts \\ []) do
    Shared.test_chat_connection(__MODULE__, opts, %{role: "user", content: "ping"})
  end

  defp run_stream(req, body, pid, ref) do
    StreamParser.run(
      req,
      [url: "/v1/messages", json: body],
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
      blocks: %{},
      order: [],
      stop_reason: nil,
      input_tokens: nil,
      output_tokens: nil
    }

  defp apply_event(%{"type" => "message_start", "message" => message}, state, _pid, _ref) do
    %{state | input_tokens: total_input_tokens(message["usage"])}
  end

  defp apply_event(
         %{"type" => "content_block_start", "index" => index, "content_block" => block},
         state,
         _pid,
         _ref
       ) do
    %{
      state
      | blocks: Map.put(state.blocks, index, new_block(block)),
        order: state.order ++ [index]
    }
  end

  defp apply_event(
         %{"type" => "content_block_delta", "index" => index, "delta" => delta},
         state,
         pid,
         ref
       ) do
    apply_block_delta(delta, index, state, pid, ref)
  end

  defp apply_event(%{"type" => "message_delta"} = event, state, _pid, _ref) do
    delta = event["delta"] || %{}
    usage = event["usage"] || %{}

    %{
      state
      | stop_reason: delta["stop_reason"] || state.stop_reason,
        output_tokens: usage["output_tokens"] || state.output_tokens
    }
  end

  # e.g. `overloaded_error` mid-stream, after the 200 status was sent.
  defp apply_event(%{"type" => "error"} = event, _state, _pid, _ref),
    do: {:error, {:provider_error, event}}

  defp apply_event(_event, state, _pid, _ref), do: state

  defp new_block(%{"type" => "tool_use", "id" => id, "name" => name}),
    do: %{type: :tool_use, id: id, name: name, json: ""}

  defp new_block(%{"type" => "text"} = block), do: %{type: :text, text: block["text"] || ""}

  defp new_block(%{"type" => "thinking"} = block),
    do: %{type: :thinking, thinking: block["thinking"] || "", signature: block["signature"]}

  defp new_block(%{"type" => "redacted_thinking"} = block),
    do: %{type: :redacted_thinking, data: block["data"]}

  defp new_block(_block), do: %{type: :other}

  defp apply_block_delta(%{"type" => "text_delta", "text" => text}, index, state, pid, ref) do
    send(pid, {:llm_stream_delta, ref, text})
    update_in(state, [Access.key!(:blocks), index, :text], &((&1 || "") <> text))
  end

  defp apply_block_delta(
         %{"type" => "input_json_delta", "partial_json" => partial},
         index,
         state,
         _pid,
         _ref
       ) do
    update_in(state, [Access.key!(:blocks), index, :json], &((&1 || "") <> partial))
  end

  defp apply_block_delta(
         %{"type" => "thinking_delta", "thinking" => text},
         index,
         state,
         _pid,
         _ref
       ) do
    update_in(state, [Access.key!(:blocks), index, :thinking], &((&1 || "") <> text))
  end

  defp apply_block_delta(
         %{"type" => "signature_delta", "signature" => signature},
         index,
         state,
         _pid,
         _ref
       ) do
    put_in(state, [Access.key!(:blocks), index, :signature], signature)
  end

  defp apply_block_delta(_delta, _index, state, _pid, _ref), do: state

  defp finalize_stream(state) do
    blocks = Enum.map(state.order, &Map.fetch!(state.blocks, &1))

    case finalize_tool_calls(blocks) do
      {:error, _reason} = error ->
        error

      tool_calls ->
        %{
          content: finalize_text(blocks),
          tool_calls: tool_calls,
          thinking_blocks: Enum.flat_map(blocks, &persisted_thinking_block/1),
          stop_reason: normalize_stop_reason(tool_calls, state.stop_reason),
          input_tokens: state.input_tokens,
          output_tokens: state.output_tokens
        }
    end
  end

  defp persisted_thinking_block(%{type: :thinking} = block),
    do: [%{"type" => "thinking", "thinking" => block.thinking, "signature" => block.signature}]

  defp persisted_thinking_block(%{type: :redacted_thinking} = block),
    do: [%{"type" => "redacted_thinking", "data" => block.data}]

  defp persisted_thinking_block(_block), do: []

  defp finalize_text(blocks) do
    case Enum.filter(blocks, &(&1.type == :text)) do
      [] -> nil
      text_blocks -> Enum.map_join(text_blocks, "", & &1.text)
    end
  end

  defp finalize_tool_calls(blocks) do
    blocks
    |> Enum.filter(&(&1.type == :tool_use))
    |> Enum.reduce_while([], fn block, acc ->
      case StreamParser.decode_tool_json(block.json) do
        {:ok, input} -> {:cont, [%{id: block.id, name: block.name, input: input} | acc]}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
    |> case do
      {:error, _reason} = error -> error
      tool_calls -> Enum.reverse(tool_calls)
    end
  end

  defp build_body(messages, opts, model) do
    %{
      model: model,
      max_tokens: max_tokens(opts),
      messages: messages,
      thinking: %{type: "adaptive"}
    }
    |> maybe_put_system(opts[:system])
    |> Shared.maybe_put_tools(opts[:tools])
  end

  # The Settings form stores `:max_tokens` as a trimmed string, which the
  # API rejects — anything that isn't a positive integer falls back to the
  # default.
  defp max_tokens(opts) do
    case Keyword.get_lazy(opts, :max_tokens, fn ->
           Equuleus.Config.get(__MODULE__, :max_tokens)
         end) do
      value when is_integer(value) and value > 0 ->
        value

      value when is_binary(value) ->
        case Integer.parse(String.trim(value)) do
          {parsed, ""} when parsed > 0 -> parsed
          _invalid -> @default_max_tokens
        end

      _missing ->
        @default_max_tokens
    end
  end

  defp maybe_put_system(body, nil), do: body

  defp maybe_put_system(body, system) do
    Map.put(body, :system, [%{type: "text", text: system, cache_control: %{type: "ephemeral"}}])
  end

  defp normalize_chat(%{"content" => content, "stop_reason" => stop_reason, "usage" => usage}) do
    tool_calls = extract_tool_calls(content)

    %{
      content: extract_text(content),
      tool_calls: tool_calls,
      thinking_blocks: Enum.filter(content, &(&1["type"] in @thinking_block_types)),
      stop_reason: normalize_stop_reason(tool_calls, stop_reason),
      input_tokens: total_input_tokens(usage),
      output_tokens: usage["output_tokens"]
    }
  end

  defp normalize_chat(body), do: Shared.unexpected_response(body)

  defp extract_text(content) do
    case Enum.filter(content, &(&1["type"] == "text")) do
      [] -> nil
      blocks -> Enum.map_join(blocks, "", & &1["text"])
    end
  end

  defp extract_tool_calls(content) do
    content
    |> Enum.filter(&(&1["type"] == "tool_use"))
    |> Enum.map(fn block -> %{id: block["id"], name: block["name"], input: block["input"]} end)
  end

  # Prompt-cache reads/writes are reported separately from `input_tokens`;
  # folding them in keeps the prompt size and cost estimate honest (see
  # `Equuleus.LLM.Pricing` for the rate approximation).
  defp total_input_tokens(%{"input_tokens" => input} = usage) when is_integer(input) do
    input + (usage["cache_creation_input_tokens"] || 0) + (usage["cache_read_input_tokens"] || 0)
  end

  defp total_input_tokens(_usage), do: nil

  # A missing stop reason means the stream ended before `message_delta`
  # (e.g. a dropped connection), so it is an error rather than a clean answer.
  defp normalize_stop_reason(tool_calls, stop_reason),
    do: Shared.stop_reason(tool_calls, stop_reason, &map_stop_reason/1)

  defp map_stop_reason("end_turn"), do: :end_turn
  defp map_stop_reason("max_tokens"), do: :max_tokens
  defp map_stop_reason("pause_turn"), do: :pause_turn
  defp map_stop_reason("refusal"), do: :refusal
  defp map_stop_reason(_other), do: :error

  defp request(opts, api_key) do
    Shared.new_request(__MODULE__, opts,
      headers: [
        {"x-api-key", api_key},
        {"anthropic-version", @anthropic_version}
      ]
    )
  end
end
