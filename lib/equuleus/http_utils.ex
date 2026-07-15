defmodule Equuleus.HttpUtils do
  @moduledoc """
  Small helpers shared by HTTP clients (`Equuleus.Edgar`, `Equuleus.Scraper`)
  for handling non-200 responses.
  """

  @max_body_length 2_000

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
end
