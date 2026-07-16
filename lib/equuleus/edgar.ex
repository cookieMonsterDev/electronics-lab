defmodule Equuleus.Edgar do
  @moduledoc """
  Client for SEC EDGAR's public JSON APIs:

    * `submissions/1` — company profile + filing history
    * `company_facts/1` — structured XBRL facts (companyfacts)
    * `company_tickers/0` — the bulk ticker -> CIK map

  No API key is required, but SEC's fair-access policy requires a
  descriptive `User-Agent` and no more than ~10 requests/second; every
  request is serialized through `Equuleus.Edgar.RateLimiter`.

  Configured under `config :equuleus, Equuleus.Edgar` with `:user_agent`
  (from `EDGAR_USER_AGENT`) and optional `:req_options` (merged into every
  request; used in tests to inject a `Req.Test` plug).
  """

  alias Equuleus.Edgar.RateLimiter
  alias Equuleus.HttpUtils

  @doc "Zero-pads a CIK (numeric or string) to SEC's 10-digit format."
  def pad_cik(cik) do
    cik |> to_string() |> String.pad_leading(10, "0")
  end

  @doc "Company profile + filing history for a CIK."
  def submissions(cik, opts \\ []) do
    get("https://data.sec.gov", "/submissions/CIK#{pad_cik(cik)}.json", opts)
  end

  @doc "All structured XBRL facts (companyfacts) for a CIK."
  def company_facts(cik, opts \\ []) do
    get("https://data.sec.gov", "/api/xbrl/companyfacts/CIK#{pad_cik(cik)}.json", opts)
  end

  @doc "Bulk ticker -> CIK map (~10k entries), refreshed by SEC periodically."
  def company_tickers(opts \\ []) do
    get("https://www.sec.gov", "/files/company_tickers.json", opts)
  end

  @doc """
  Fetches a filing document's raw body (HTML) from its full URL — e.g. a
  filing's `primary_doc_url` under `sec.gov/Archives`. Unlike the JSON
  endpoints above, `url` is already absolute; the body is returned as-is
  (Req only auto-decodes JSON responses, and SEC serves filings as
  `text/html`).

  Streams the response and aborts mid-stream once `:max_bytes` (default
  25 MB) is exceeded, returning `{:error, {:body_too_large, bytes_seen}}`
  without buffering the full body.
  """
  def fetch_document(url, opts \\ []) do
    throttle(opts)
    # Filing HTML can be multi-MB; stream + abort rather than buffering first.
    max_bytes = Keyword.get(opts, :max_bytes, HttpUtils.default_max_body_bytes())

    [url: url, headers: [{"user-agent", user_agent(opts)}]]
    |> Keyword.merge(retry_options(opts))
    |> Keyword.merge(req_options(opts))
    |> HttpUtils.request_capped(max_bytes)
    |> handle_document_response()
  end

  defp get(base_url, path, opts) do
    throttle(opts)

    [
      base_url: base_url,
      url: path,
      headers: [{"user-agent", user_agent(opts)}]
    ]
    |> Keyword.merge(retry_options(opts))
    |> Keyword.merge(req_options(opts))
    |> Req.request()
    |> handle_response()
  end

  # RateLimiter replies with wait_ms immediately; sleep here so the GenServer
  # mailbox never blocks on Process.sleep.
  defp throttle(opts) do
    wait_ms = RateLimiter.throttle(Keyword.get(opts, :rate_limiter, RateLimiter))
    if wait_ms > 0, do: Process.sleep(wait_ms)
    :ok
  end

  # `:safe_transient` already retries 408/429/5xx + transport errors; pin a
  # longer backoff so a burst of 429s from SEC doesn't exhaust attempts in
  # under a second. Re-enter the rate limiter before each retry so transient
  # backoffs don't burst past the fair-access ceiling.
  defp retry_options(opts) do
    rate_limiter = Keyword.get(opts, :rate_limiter, RateLimiter)

    [
      retry: :safe_transient,
      max_retries: 5,
      retry_delay: fn n ->
        wait_ms = RateLimiter.throttle(rate_limiter)
        if wait_ms > 0, do: Process.sleep(wait_ms)
        edgar_retry_delay(n)
      end
    ]
  end

  defp edgar_retry_delay(n), do: trunc(:math.pow(2, n) * 400)

  defp handle_response({:ok, %Req.Response{status: 200, body: body}}), do: {:ok, body}

  defp handle_response({:ok, %Req.Response{status: status, body: body}}),
    do: {:error, {:http_error, status, HttpUtils.truncate_body(body)}}

  defp handle_response({:error, reason}), do: {:error, reason}

  defp handle_document_response({:ok, %Req.Response{status: 200, body: body}})
       when is_binary(body),
       do: {:ok, body}

  defp handle_document_response({:ok, %Req.Response{status: 200, body: body}}),
    do: {:ok, body}

  defp handle_document_response({:error, {:body_too_large, _size}} = error), do: error

  defp handle_document_response(other), do: handle_response(other)

  defp user_agent(opts),
    do: Keyword.get(opts, :user_agent, Equuleus.Config.fetch!(__MODULE__, :user_agent))

  defp req_options(opts), do: Equuleus.Config.req_options(__MODULE__, opts)
end
