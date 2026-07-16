defmodule Equuleus.HttpUtils do
  @moduledoc """
  Small helpers shared by HTTP clients (`Equuleus.Edgar`, `Equuleus.Scraper`)
  for handling non-200 responses and streaming size-capped downloads.
  """

  @max_body_length 2_000

  # Shared default for EDGAR filing documents and scraped articles — refuse
  # pathological responses rather than materializing them into the BEAM.
  @default_max_body_bytes 25_000_000

  @doc "Default response-body size cap (bytes) for document/article fetches."
  @spec default_max_body_bytes() :: pos_integer()
  def default_max_body_bytes, do: @default_max_body_bytes

  @doc """
  Truncates an error response body to `#{@max_body_length}` bytes before
  it's embedded in an `{:error, {:http_error, status, body}}` tuple — a
  non-200 body can be a multi-MB HTML page (a filing document, a scraped
  article), and that tuple often ends up `inspect`ed into logs or a flash
  message. Non-binary bodies (already-decoded JSON) pass through
  untouched, since those come from small, structured API error responses.
  """
  @spec truncate_body(term()) :: term()
  def truncate_body(body) when is_binary(body) and byte_size(body) > @max_body_length do
    binary_part(body, 0, @max_body_length) <> "... (truncated)"
  end

  def truncate_body(body), do: body

  @doc """
  Runs a Req request while streaming the response body through a running
  byte counter. Aborts mid-stream (via `into:`) once `max_bytes` is
  exceeded, so a pathological response is never fully buffered before
  rejection.

  Returns:

    * `{:ok, %Req.Response{body: binary()}}` on success (any status —
      callers still interpret non-200s)
    * `{:error, {:body_too_large, bytes_seen}}` when the cap is hit
    * `{:error, reason}` on transport / Req errors
  """
  @spec request_capped(keyword(), pos_integer()) ::
          {:ok, Req.Response.t()}
          | {:error, {:body_too_large, non_neg_integer()}}
          | {:error, term()}
  def request_capped(request_opts, max_bytes)
      when is_list(request_opts) and is_integer(max_bytes) and max_bytes > 0 do
    into = &accumulate_chunk(&1, &2, max_bytes)

    case request_opts |> Keyword.put(:into, into) |> Req.request() do
      {:ok, %Req.Response{body: {:body_too_large, size}}} ->
        {:error, {:body_too_large, size}}

      {:ok, %Req.Response{body: {iodata, _size}} = response} ->
        {:ok, %{response | body: IO.iodata_to_binary(iodata)}}

      {:ok, %Req.Response{} = response} ->
        {:ok, response}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp accumulate_chunk({:data, chunk}, {req, resp}, max_bytes) do
    {iodata, size} =
      case resp.body do
        {iodata, size} when is_list(iodata) and is_integer(size) -> {iodata, size}
        _ -> {[], 0}
      end

    chunk_size = IO.iodata_length(chunk)
    new_size = size + chunk_size

    if new_size > max_bytes do
      {:halt, {req, %{resp | body: {:body_too_large, new_size}}}}
    else
      {:cont, {req, %{resp | body: {[iodata, chunk], new_size}}}}
    end
  end
end
