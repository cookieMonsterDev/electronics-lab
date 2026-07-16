defmodule Equuleus.Scraper do
  @moduledoc """
  Fetches a URL and extracts its readable article text, for
  `Equuleus.Materials`' URL-based ingestion.

  Checks the target host's `/robots.txt` for a blanket `Disallow` under a
  `User-agent: *` block before fetching the page (a deliberately simple
  reader — no per-bot rule sets, no `Allow`-overrides-`Disallow`
  precedence — enough to respect an unambiguous disallow, in the same
  fair-access spirit as `Equuleus.Edgar`'s SEC rate limiting).

  Configured under `config :equuleus, Equuleus.Scraper` with `:user_agent`
  (from `SCRAPER_USER_AGENT`) and optional `:req_options` (merged into every
  request; used in tests to inject a `Req.Test` plug).
  """

  alias Equuleus.HttpUtils

  @doc """
  Fetches `url` and extracts its readable text (drops script/style/nav/
  header/footer, keeps the rest). Returns `{:error, :disallowed_by_robots_txt}`
  if the host's robots.txt blanket-disallows the path.

  Streams the page body and aborts once `:max_bytes` (default 25 MB) is
  exceeded — `{:error, {:body_too_large, bytes_seen}}`. Malformed HTML is
  returned as `{:error, {:html_parse_error, reason}}` rather than raising.
  """
  def fetch_article(url, opts \\ []) do
    max_bytes = Keyword.get(opts, :max_bytes, HttpUtils.default_max_body_bytes())

    with :ok <- check_robots(url, opts, max_bytes),
         {:ok, html} <- get(url, opts, max_bytes),
         {:ok, text} <- extract_text(html) do
      {:ok, text}
    end
  end

  defp check_robots(url, opts, max_bytes) do
    uri = URI.parse(url)

    case get("#{uri.scheme}://#{uri.authority}/robots.txt", opts, max_bytes) do
      {:ok, robots_txt} ->
        if allowed?(robots_txt, uri.path || "/"),
          do: :ok,
          else: {:error, :disallowed_by_robots_txt}

      # No robots.txt (or unreachable) — proceed; most sites without one
      # intend open access, and unlike SEC EDGAR there's no fair-access
      # policy mandating one exist.
      {:error, _reason} ->
        :ok
    end
  end

  defp allowed?(robots_txt, path) do
    normalized_path = String.downcase(path)

    robots_txt
    |> String.split("\n")
    |> Enum.map(&(&1 |> String.trim() |> String.downcase()))
    |> wildcard_disallow_rules()
    |> Enum.reject(&(&1 == ""))
    |> Enum.all?(&(not String.starts_with?(normalized_path, &1)))
  end

  defp wildcard_disallow_rules(lines) do
    {_in_wildcard_block?, rules} =
      Enum.reduce(lines, {false, []}, fn line, {in_wildcard_block?, rules} ->
        case {in_wildcard_block?, line} do
          {_, "user-agent:" <> _ = line} ->
            {Regex.match?(~r/^user-agent:\s*\*/i, line), rules}

          {true, "disallow:" <> path} ->
            {true, [String.trim(path) | rules]}

          _ ->
            {in_wildcard_block?, rules}
        end
      end)

    rules
  end

  defp extract_text(html) do
    with {:ok, document} <- Floki.parse_document(html) do
      text =
        document
        |> Floki.filter_out("script")
        |> Floki.filter_out("style")
        |> Floki.filter_out("nav")
        |> Floki.filter_out("header")
        |> Floki.filter_out("footer")
        |> Floki.text(sep: "\n")
        |> String.trim()

      {:ok, text}
    else
      {:error, reason} -> {:error, {:html_parse_error, reason}}
    end
  rescue
    e -> {:error, {:html_parse_error, Exception.message(e)}}
  end

  defp get(url, opts, max_bytes) do
    [url: url, headers: [{"user-agent", user_agent(opts)}], retry: :safe_transient]
    |> Keyword.merge(req_options(opts))
    |> HttpUtils.request_capped(max_bytes)
    |> handle_response()
  end

  defp handle_response({:ok, %Req.Response{status: 200, body: body}}), do: {:ok, body}

  defp handle_response({:ok, %Req.Response{status: status, body: body}}),
    do: {:error, {:http_error, status, HttpUtils.truncate_body(body)}}

  defp handle_response({:error, reason}), do: {:error, reason}

  defp user_agent(opts),
    do: Keyword.get(opts, :user_agent, Equuleus.Config.fetch!(__MODULE__, :user_agent))

  defp req_options(opts), do: Equuleus.Config.req_options(__MODULE__, opts)
end
