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

  alias Equuleus.LLM.StreamParser

  @impl true
  def chat(messages, opts \\ []) do
    case api_key(opts) do
      nil ->
        {:error, :missing_api_key}

      api_key ->
        opts
        |> request(api_key)
        |> Req.post(url: "/chat/completions", json: build_body(messages, opts))
        |> handle_chat_response()
    end
  end

  @impl true
  def stream_chat(messages, tools, opts, pid) do
    case api_key(opts) do
      nil ->
        {:error, :missing_api_key}

      api_key ->
        body =
          messages
          |> build_body(Keyword.put(opts, :tools, tools))
          |> Map.merge(%{stream: true, stream_options: %{include_usage: true}})

        req = request(opts, api_key)
        ref = make_ref()

        {:ok, task_pid} =
          Task.Supervisor.start_child(Equuleus.TaskSupervisor, fn ->
            run_stream(req, body, pid, ref)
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
        body = %{model: embed_model(opts), input: texts}

        opts
        |> request(api_key)
        |> Req.post(url: "/embeddings", json: body)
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
    case chat([%{role: "user", content: "ping"}], Keyword.put_new(opts, :max_tokens, 1)) do
      {:ok, _response} -> {:ok, %{}}
      {:error, reason} -> {:error, reason}
    end
  end

  defp run_stream(req, body, pid, ref) do
    StreamParser.run(
      req,
      [url: "/chat/completions", json: body],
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
      tool_calls: %{},
      order: [],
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

      "[DONE]" ->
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

  defp apply_event(%{"choices" => [choice | _]} = event, state, pid, ref) do
    state = apply_delta(choice["delta"] || %{}, state, pid, ref)
    state = %{state | finish_reason: choice["finish_reason"] || state.finish_reason}
    apply_usage(event["usage"], state)
  end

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

      case decode_tool_json(arguments) do
        {:ok, input} -> {:cont, [%{id: id, name: name, input: input} | acc]}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
    |> case do
      {:error, _reason} = error -> error
      tool_calls -> Enum.reverse(tool_calls)
    end
  end

  defp decode_tool_json(""), do: {:ok, %{}}

  defp decode_tool_json(json) do
    case Jason.decode(json) do
      {:ok, decoded} -> {:ok, decoded}
      {:error, reason} -> {:error, {:decode_error, reason}}
    end
  end

  defp build_body(messages, opts) do
    %{model: model(opts), messages: messages}
    |> maybe_put_max_tokens(opts[:max_tokens])
    |> maybe_put_tools(opts[:tools])
  end

  defp maybe_put_max_tokens(body, nil), do: body

  defp maybe_put_max_tokens(body, max_tokens),
    do: Map.put(body, :max_completion_tokens, max_tokens)

  defp maybe_put_tools(body, tools) when tools in [nil, []], do: body
  defp maybe_put_tools(body, tools), do: Map.put(body, :tools, tools)

  defp handle_chat_response({:ok, %Req.Response{status: 200, body: body}}) do
    case normalize_chat(body) do
      {:error, _reason} = error -> error
      normalized -> {:ok, normalized}
    end
  end

  defp handle_chat_response({:ok, %Req.Response{status: status, body: body}}) do
    {:error, {:http_error, status, body}}
  end

  defp handle_chat_response({:error, reason}), do: {:error, reason}

  defp normalize_chat(%{"choices" => [choice | _], "usage" => usage}) do
    message = choice["message"] || %{}

    case normalize_tool_calls(message["tool_calls"]) do
      {:error, _reason} = error ->
        error

      tool_calls ->
        %{
          content: message["content"],
          tool_calls: tool_calls,
          stop_reason: normalize_stop_reason(choice["finish_reason"], tool_calls),
          input_tokens: usage["prompt_tokens"],
          output_tokens: usage["completion_tokens"]
        }
    end
  end

  defp normalize_tool_calls(nil), do: []

  defp normalize_tool_calls(calls) do
    calls
    |> Enum.reduce_while([], fn %{"id" => id, "function" => function}, acc ->
      case decode_tool_json(function["arguments"] || "") do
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
  defp normalize_stop_reason(_finish_reason, [_ | _]), do: :tool_use
  defp normalize_stop_reason("stop", []), do: :end_turn
  defp normalize_stop_reason("length", _tool_calls), do: :max_tokens
  defp normalize_stop_reason("content_filter", _tool_calls), do: :refusal
  defp normalize_stop_reason(_other, _tool_calls), do: :error

  defp handle_embed_response({:ok, %Req.Response{status: 200, body: %{"data" => data}}}) do
    embeddings =
      data
      |> Enum.sort_by(& &1["index"])
      |> Enum.map(& &1["embedding"])

    {:ok, embeddings}
  end

  defp handle_embed_response({:ok, %Req.Response{status: status, body: body}}) do
    {:error, {:http_error, status, body}}
  end

  defp handle_embed_response({:error, reason}), do: {:error, reason}

  defp request(opts, api_key) do
    Req.new(
      [
        base_url: base_url(opts),
        headers: [{"authorization", "Bearer #{api_key}"}]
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
