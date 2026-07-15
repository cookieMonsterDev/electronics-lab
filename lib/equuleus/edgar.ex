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
  """
  def fetch_document(url, opts \\ []) do
    RateLimiter.throttle(Keyword.get(opts, :rate_limiter, RateLimiter))

    [url: url, headers: [{"user-agent", user_agent(opts)}], retry: :safe_transient]
    |> Keyword.merge(req_options(opts))
    |> Req.request()
    |> handle_response()
  end

  defp get(base_url, path, opts) do
    RateLimiter.throttle(Keyword.get(opts, :rate_limiter, RateLimiter))

    [
      base_url: base_url,
      url: path,
      headers: [{"user-agent", user_agent(opts)}],
      retry: :safe_transient
    ]
    |> Keyword.merge(req_options(opts))
    |> Req.request()
    |> handle_response()
  end

  defp handle_response({:ok, %Req.Response{status: 200, body: body}}), do: {:ok, body}

  defp handle_response({:ok, %Req.Response{status: status, body: body}}),
    do: {:error, {:http_error, status, Equuleus.HttpUtils.truncate_body(body)}}

  defp handle_response({:error, reason}), do: {:error, reason}

  defp user_agent(opts),
    do: Keyword.get(opts, :user_agent, Equuleus.Config.fetch!(__MODULE__, :user_agent))

  defp req_options(opts), do: Equuleus.Config.req_options(__MODULE__, opts)
end
