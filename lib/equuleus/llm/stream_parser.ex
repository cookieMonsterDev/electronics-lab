defmodule Equuleus.LLM.StreamParser do
  @moduledoc """
  Shared plumbing for `Equuleus.LLM.Backend` implementations that stream a
  chat completion over a chunked HTTP response: buffering partial
  lines/events until a complete unit is available, running the request,
  and draining/decoding a non-200 error body.

  Anthropic streams SSE events (units separated by a blank line) and
  Ollama streams NDJSON (units separated by a single newline) — the unit
  separator and per-unit decoding differ, but accumulating a buffer across
  chunks, splitting off complete units, flushing whatever's left when the
  response ends, and draining/decoding an error body are identical, so
  both backends delegate that part here.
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
        send(pid, {:llm_stream_error, ref, {:http_error, status, drain(response.body)}})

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
  Reduces an async response body's chunks into one binary and decodes it
  as JSON, falling back to the raw string when the body isn't JSON (e.g. a
  plain-text error page from a proxy) — used to render a useful message
  for `run/8`'s non-200 branch.
  """
  def drain(async) do
    body = Enum.reduce(async, "", fn chunk, acc -> acc <> chunk end)

    case Jason.decode(body) do
      {:ok, decoded} -> decoded
      {:error, _} -> body
    end
  end
end
