defmodule Equuleus.LLM.StreamParser do
  @moduledoc """
  Shared plumbing for `Equuleus.LLM.Backend` implementations that stream a
  chat completion over a chunked HTTP response: buffering partial
  lines/events until a complete unit is available, running the request,
  and draining/decoding a non-200 error body.

  Anthropic, OpenAI, and Gemini all stream SSE (units separated by a blank
  line, payload on `data:` lines) — `process_sse_chunk/5` and
  `flush_trailing_sse_event/4` are the shared buffer/event-boundary
  handling for all three, parameterized by each backend's own
  `apply_event/4` for the provider-specific payload shape. Ollama streams
  NDJSON (units separated by a single newline) instead, so it only shares
  the lower-level `split_buffer/2`, `run/8`, and `drain/1`.
  """

  @doc """
  Splits `buffer` on `separator`, returning `{complete_parts, remainder}`.
  `remainder` is whatever follows the last separator — possibly a partial
  unit still waiting on more chunks, or `""` if `buffer` ended exactly on a
  separator.
  """
  def split_buffer(buffer, separator) do
    parts = String.split(buffer, separator)
    {complete, [rest]} = Enum.split(parts, -1)
    {complete, rest}
  end

  @doc """
  Runs a streaming POST request via `Req` (`into: :self`), threading
  `stream_state` through `chunk_fun.(chunk, state)` for each received
  chunk, then `flush_fun.(state)` once the body ends (the last unit isn't
  always separator-terminated), then reports the outcome to `pid`:

    * `chunk_fun`/`flush_fun` may return `{:error, reason}` to abort early
      (e.g. a malformed chunk that fails to decode) — reported as
      `{:llm_stream_error, ref, reason}`, no further processing happens.
    * Otherwise, once streaming completes, `finalize_fun.(final_state)` is
      called to build the response; if it also returns `{:error, reason}`
      that's reported the same way, otherwise its value is reported as
      `{:llm_stream_end, ref, value}`.
    * A non-200 response is reported as
      `{:llm_stream_error, ref, {:http_error, status, drain(body)}}`.
    * A transport error or any raised exception is reported as
      `{:llm_stream_error, ref, reason}` / `{:llm_stream_error, ref, {:exception, exception}}`.
  """
  def run(req, request_opts, pid, ref, stream_state, chunk_fun, flush_fun, finalize_fun) do
    case Req.post(req, request_opts ++ [into: :self]) do
      {:ok, %Req.Response{status: 200} = response} ->
        response.body
        |> Enum.reduce_while({:ok, stream_state}, fn chunk, {:ok, state} ->
          case chunk_fun.(chunk, state) do
            {:error, _reason} = error -> {:halt, error}
            new_state -> {:cont, {:ok, new_state}}
          end
        end)
        |> report_result(pid, ref, flush_fun, finalize_fun)

      {:ok, %Req.Response{status: status} = response} ->
        send(
          pid,
          {:llm_stream_error, ref, {:http_error, status, drain(response.body)}}
        )

      {:error, reason} ->
        send(pid, {:llm_stream_error, ref, reason})
    end
  rescue
    exception -> send(pid, {:llm_stream_error, ref, {:exception, exception}})
  end

  defp report_result({:error, reason}, pid, ref, _flush_fun, _finalize_fun) do
    send(pid, {:llm_stream_error, ref, reason})
  end

  defp report_result({:ok, state}, pid, ref, flush_fun, finalize_fun) do
    with {:ok, final_state} <- as_result(flush_fun.(state)),
         {:ok, result} <- as_result(finalize_fun.(final_state)) do
      send(pid, {:llm_stream_end, ref, result})
    else
      {:error, reason} -> send(pid, {:llm_stream_error, ref, reason})
    end
  end

  defp as_result({:error, _reason} = error), do: error
  defp as_result(value), do: {:ok, value}

  @doc """
  Reduces an async response body's chunks into one binary (via iodata, so
  large proxy error pages don't reallocate on every chunk) and decodes it
  as JSON, falling back to the raw string when the body isn't JSON (e.g. a
  plain-text error page from a proxy) — used to render a useful message
  for `run/8`'s non-200 branch. The result is truncated via
  `HttpUtils.truncate_body/1` before it lands in an error tuple.
  """
  def drain(async) do
    body =
      async
      |> Enum.reduce([], fn chunk, acc -> [acc, chunk] end)
      |> IO.iodata_to_binary()

    decoded =
      case Jason.decode(body) do
        {:ok, decoded} -> decoded
        {:error, _} -> body
      end

    Equuleus.HttpUtils.truncate_body(decoded)
  end

  @doc """
  Starts `stream_fun.(ref)` in a supervised task and returns
  `{:ok, ref, task_pid}` — the shared tail of every `Backend.stream_chat/4`
  implementation, so the caller only builds the request and reads its own
  response shape. `stream_fun` should eventually call `run/8` (directly or
  via a small `run_stream/*` wrapper) so `ref`-tagged `:llm_stream_*`
  messages reach the caller-supplied `pid`.
  """
  @spec start_stream_task((reference() -> any())) :: {:ok, reference(), pid()}
  def start_stream_task(stream_fun) do
    ref = make_ref()

    {:ok, task_pid} =
      Task.Supervisor.start_child(Equuleus.TaskSupervisor, fn -> stream_fun.(ref) end)

    {:ok, ref, task_pid}
  end

  @doc """
  Buffers `chunk` onto `state.buffer`, splits off complete SSE events
  (blank-line separated), and applies `apply_event_fun.(decoded_json,
  state, pid, ref)` to each one's decoded `data:` payload — same
  reduce/halt contract `apply_event_fun` clauses already use (return the
  new state, or `{:error, reason}` to abort the stream). Shared by every
  SSE backend (Anthropic/OpenAI/Gemini); each supplies its own
  `apply_event/4` for the provider-specific event shape.
  """
  @spec process_sse_chunk(binary(), map(), pid(), reference(), (map(),
                                                                map(),
                                                                pid(),
                                                                reference() ->
                                                                  map() | {:error, term()})) ::
          map() | {:error, term()}
  def process_sse_chunk(chunk, state, pid, ref, apply_event_fun) do
    # Gemini (and some proxies) frame SSE with CRLF (`\r\n\r\n`). Splitting
    # only on LF `\n\n` never finds those boundaries — all `data:` payloads
    # get joined into one invalid JSON blob and Jason fails. The buffer is
    # normalized together with the chunk because a CRLF can be split across
    # chunks (one ending in `\r`, the next starting with `\n`).
    {events, rest} = split_buffer(normalize_sse_newlines(state.buffer <> chunk), "\n\n")

    Enum.reduce_while(events, {:ok, %{state | buffer: rest}}, fn event, {:ok, acc} ->
      case apply_sse_event(event, acc, pid, ref, apply_event_fun) do
        {:error, _reason} = error -> {:halt, error}
        new_state -> {:cont, {:ok, new_state}}
      end
    end)
    |> case do
      {:ok, state} -> state
      {:error, _reason} = error -> error
    end
  end

  @doc """
  The last SSE event of a stream isn't always terminated by a trailing
  blank line (a single `Req.Test` chunk, or a real connection that closes
  right after the final write), so whatever's left in `state.buffer` once
  the response ends still needs to be parsed as one final event.
  """
  @spec flush_trailing_sse_event(map(), pid(), reference(), (map(), map(), pid(), reference() ->
                                                               map() | {:error, term()})) ::
          map() | {:error, term()}
  def flush_trailing_sse_event(state, pid, ref, apply_event_fun),
    do:
      apply_sse_event(
        normalize_sse_newlines(state.buffer),
        state,
        pid,
        ref,
        apply_event_fun
      )

  defp normalize_sse_newlines(text), do: String.replace(text, "\r\n", "\n")

  defp apply_sse_event(event_text, state, pid, ref, apply_event_fun) do
    case extract_event_data(event_text) do
      nil ->
        state

      # OpenAI terminates with `data: [DONE]`. Gemini's native
      # `streamGenerateContent?alt=sse` may terminate with `data: DONE`
      # (no brackets). Neither is JSON — treat both as end-of-stream.
      terminator when terminator in ["[DONE]", "DONE"] ->
        state

      json ->
        case Jason.decode(json) do
          {:ok, decoded} -> apply_event_fun.(decoded, state, pid, ref)
          {:error, reason} -> {:error, {:decode_error, reason}}
        end
    end
  end

  @doc "Extracts and joins every `data:` line's payload from one SSE event's raw text, or `nil` if it has none."
  @spec extract_event_data(String.t()) :: String.t() | nil
  def extract_event_data(event_text) do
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

  @doc """
  Decodes a tool call's accumulated JSON-string arguments, treating an
  empty string (a tool call with no arguments) as `{}` rather than a
  decode error. Shared by every backend whose wire format carries tool
  arguments as a JSON string (Anthropic/OpenAI) rather than a native
  object (Gemini/Ollama).
  """
  @spec decode_tool_json(String.t()) :: {:ok, map()} | {:error, {:decode_error, term()}}
  def decode_tool_json(""), do: {:ok, %{}}

  def decode_tool_json(json) do
    case Jason.decode(json) do
      {:ok, decoded} -> {:ok, decoded}
      {:error, reason} -> {:error, {:decode_error, reason}}
    end
  end
end
