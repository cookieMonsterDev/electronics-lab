defmodule Equuleus.LLM.Backend.Anthropic do
  @moduledoc """
  Chat backend for the Anthropic Messages API (raw HTTP via `Req` — there is
  no official Elixir SDK).

  Configured under `config :equuleus, Equuleus.LLM.Backend.Anthropic` with
  `:base_url`, `:default_model`, `:max_tokens`, `:api_key` (from
  `ANTHROPIC_API_KEY`, never checked into the repo), and optional
  `:req_options` (merged into every request; used in tests to inject a
  `Req.Test` plug).

  Anthropic has no embeddings endpoint, so `embed/2` always errors —
  embeddings come from a local backend instead (see `Equuleus.LLM.Backend.Ollama`).
  """

  @behaviour Equuleus.LLM.Backend

  alias Equuleus.LLM.StreamParser

  @anthropic_version "2023-06-01"
  @default_max_tokens 16_000

  @impl true
  def chat(messages, opts \\ []) do
    case api_key(opts) do
      nil ->
        {:error, :missing_api_key}

      api_key ->
        opts
        |> request(api_key)
        |> Req.post(url: "/v1/messages", json: build_body(messages, opts))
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
          |> Map.put(:stream, true)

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
  def embed(_texts, _opts \\ []) do
    {:error, :not_supported}
  end

  @impl true
  def config_spec do
    [
      %{key: :api_key, type: :secret, label: "API Key", required: true},
      %{key: :base_url, type: :string, label: "Base URL", required: false},
      %{key: :default_model, type: :string, label: "Chat model", required: true},
      %{key: :max_tokens, type: :string, label: "Max tokens", required: false}
    ]
  end

  @impl true
  def capabilities, do: [:chat, :streaming, :tools]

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
      [url: "/v1/messages", json: body],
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
      blocks: %{},
      order: [],
      stop_reason: nil,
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

  defp apply_event(%{"type" => "message_start", "message" => message}, state, _pid, _ref) do
    %{state | input_tokens: get_in(message, ["usage", "input_tokens"])}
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

  defp apply_event(_event, state, _pid, _ref), do: state

  defp new_block(%{"type" => "tool_use", "id" => id, "name" => name}),
    do: %{type: :tool_use, id: id, name: name, json: ""}

  defp new_block(%{"type" => "text"} = block), do: %{type: :text, text: block["text"] || ""}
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
          stop_reason: normalize_stop_reason(state.stop_reason || "end_turn"),
          input_tokens: state.input_tokens,
          output_tokens: state.output_tokens
        }
    end
  end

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
      case decode_tool_json(block.json) do
        {:ok, input} -> {:cont, [%{id: block.id, name: block.name, input: input} | acc]}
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
    %{
      model: Keyword.get(opts, :model, Equuleus.Config.fetch!(__MODULE__, :default_model)),
      max_tokens:
        Keyword.get(
          opts,
          :max_tokens,
          Equuleus.Config.get(__MODULE__, :max_tokens, @default_max_tokens)
        ),
      messages: messages,
      thinking: %{type: "adaptive"}
    }
    |> maybe_put_system(opts[:system])
    |> maybe_put_tools(opts[:tools])
  end

  defp maybe_put_system(body, nil), do: body

  defp maybe_put_system(body, system) do
    Map.put(body, :system, [%{type: "text", text: system, cache_control: %{type: "ephemeral"}}])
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

  defp normalize_chat(%{"content" => content, "stop_reason" => stop_reason, "usage" => usage}) do
    %{
      content: extract_text(content),
      tool_calls: extract_tool_calls(content),
      stop_reason: normalize_stop_reason(stop_reason),
      input_tokens: usage["input_tokens"],
      output_tokens: usage["output_tokens"]
    }
  end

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

  defp normalize_stop_reason("end_turn"), do: :end_turn
  defp normalize_stop_reason("tool_use"), do: :tool_use
  defp normalize_stop_reason("max_tokens"), do: :max_tokens
  defp normalize_stop_reason("pause_turn"), do: :pause_turn
  defp normalize_stop_reason("refusal"), do: :refusal
  defp normalize_stop_reason(_other), do: :error

  defp request(opts, api_key) do
    Req.new(
      [
        base_url: base_url(opts),
        headers: [
          {"x-api-key", api_key},
          {"anthropic-version", @anthropic_version}
        ]
      ] ++ req_options(opts)
    )
  end

  defp base_url(opts),
    do: Keyword.get(opts, :base_url, Equuleus.Config.get(__MODULE__, :base_url))

  defp api_key(opts), do: Keyword.get(opts, :api_key, Equuleus.Config.get(__MODULE__, :api_key))

  defp req_options(opts), do: Equuleus.Config.req_options(__MODULE__, opts)
end
