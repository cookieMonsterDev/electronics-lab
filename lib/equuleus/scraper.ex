defmodule Equuleus.Scraper do
  @moduledoc """
  Fetches a URL and extracts its readable article text, for
  `Equuleus.Materials`' URL-based ingestion — see `docs/build-plan.md`
  §4.4/§7 Phase 4.

  Checks the target host's `/robots.txt` for a blanket `Disallow` under a
  `User-agent: *` block before fetching the page (a deliberately simple
  reader — no per-bot rule sets, no `Allow`-overrides-`Disallow`
  precedence — enough to respect an unambiguous disallow, in the same
  fair-access spirit as `Equuleus.Edgar`'s SEC rate limiting).

  Configured under `config :equuleus, Equuleus.Scraper` with `:user_agent`
  (from `SCRAPER_USER_AGENT`) and optional `:req_options` (merged into every
  request; used in tests to inject a `Req.Test` plug).
  """

  @doc """
  Fetches `url` and extracts its readable text (drops script/style/nav/
  header/footer, keeps the rest). Returns `{:error, :disallowed_by_robots_txt}`
  if the host's robots.txt blanket-disallows the path.
  """
  def fetch_article(url, opts \\ []) do
    with :ok <- check_robots(url, opts),
         {:ok, html} <- get(url, opts) do
      {:ok, extract_text(html)}
    end
  end

  defp check_robots(url, opts) do
    uri = URI.parse(url)

    case get("#{uri.scheme}://#{uri.authority}/robots.txt", opts) do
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
    robots_txt
    |> String.split("\n")
    |> Enum.map(&(&1 |> String.trim() |> String.downcase()))
    |> wildcard_disallow_rules()
    |> Enum.reject(&(&1 == ""))
    |> Enum.all?(&(not String.starts_with?(path, &1)))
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
    html
    |> Floki.parse_document!()
    |> Floki.filter_out("script")
    |> Floki.filter_out("style")
    |> Floki.filter_out("nav")
    |> Floki.filter_out("header")
    |> Floki.filter_out("footer")
    |> Floki.text(sep: "\n")
    |> String.trim()
  end

  defp get(url, opts) do
    [url: url, headers: [{"user-agent", user_agent(opts)}]]
    |> Keyword.merge(req_options(opts))
    |> Req.request()
    |> handle_response()
  end

  defp handle_response({:ok, %Req.Response{status: 200, body: body}}), do: {:ok, body}

  defp handle_response({:ok, %Req.Response{status: status, body: body}}),
    do: {:error, {:http_error, status, body}}

  defp handle_response({:error, reason}), do: {:error, reason}

  defp user_agent(opts), do: Keyword.get(opts, :user_agent, Keyword.fetch!(config(), :user_agent))

  defp req_options(opts),
    do: Keyword.get(opts, :req_options, Keyword.get(config(), :req_options, []))

  defp config, do: Application.get_env(:equuleus, __MODULE__, [])
end
