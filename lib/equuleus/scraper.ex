defmodule Equuleus.Scraper do
  @moduledoc """
  Fetches a URL and extracts its readable article text, for
  `Equuleus.Materials`' URL-based ingestion.

  Checks the target host's `/robots.txt` for a blanket `Disallow` under a
  `User-agent: *` block before fetching the page (a deliberately simple
  reader — no per-bot rule sets, no `Allow`-overrides-`Disallow`
  precedence — enough to respect an unambiguous disallow, in the same
  fair-access spirit as `Equuleus.Edgar`'s SEC rate limiting).

  ## Outbound URL guard

  Every request (the page, its robots.txt, and each redirect hop) goes
  through `validate_url/1`, which allows only `http`/`https` URLs and rejects
  hosts that obviously point at the local machine or network: `localhost`,
  `*.localhost`, `*.local`, and literal IPv4/IPv6 addresses in the
  unspecified, loopback, private, carrier-grade NAT, link-local,
  unique-local, multicast, documentation, benchmarking, and reserved ranges
  (including IPv4-mapped and NAT64 IPv6 and shorthand/numeric IPv4 forms
  such as `127.1` or `2130706433`).
  Redirects are followed manually (at most 5 hops) so each hop is re-checked.

  Not covered: hostnames are *not* resolved before connecting, so a public
  DNS name that resolves to a private address (or DNS rebinding) is not
  blocked. This keeps the check pure and the test suite offline.

  Configured under `config :equuleus, Equuleus.Scraper` with `:user_agent`
  (from `SCRAPER_USER_AGENT`) and optional `:req_options` (merged into every
  request; used in tests to inject a `Req.Test` plug).
  """

  import Bitwise

  alias Equuleus.HttpUtils

  @max_redirects 5
  @redirect_statuses [301, 302, 303, 307, 308]

  @doc """
  Fetches `url` and extracts its readable text (drops script/style/nav/
  header/footer, keeps the rest). Returns `{:error, :disallowed_by_robots_txt}`
  if the host's robots.txt blanket-disallows the path, and
  `{:error, {:blocked_url, reason}}` for URLs rejected by `validate_url/1`.

  Streams the page body and aborts once `:max_bytes` (default 25 MB) is
  exceeded — `{:error, {:body_too_large, bytes_seen}}`. Malformed HTML is
  returned as `{:error, {:html_parse_error, reason}}` rather than raising.
  """
  def fetch_article(url, opts \\ []) do
    max_bytes = Keyword.get(opts, :max_bytes, HttpUtils.default_max_body_bytes())

    with {:ok, uri} <- validate_url(url),
         :ok <- check_robots(uri, opts, max_bytes),
         {:ok, html} <- get(url, opts, max_bytes),
         {:ok, text} <- extract_text(html) do
      {:ok, text}
    end
  end

  @doc """
  Checks that `url` is safe to fetch (see "Outbound URL guard" in the
  moduledoc). Returns `{:ok, %URI{}}` or `{:error, {:blocked_url, reason}}`.
  """
  @spec validate_url(String.t()) :: {:ok, URI.t()} | {:error, {:blocked_url, atom()}}
  def validate_url(url) when is_binary(url) do
    case URI.new(url) do
      {:ok, %URI{scheme: scheme}} when scheme not in ["http", "https"] ->
        {:error, {:blocked_url, :unsupported_scheme}}

      {:ok, %URI{host: host} = uri} when is_binary(host) and host != "" ->
        if blocked_host?(host), do: {:error, {:blocked_url, :private_host}}, else: {:ok, uri}

      _ ->
        {:error, {:blocked_url, :invalid_url}}
    end
  end

  defp blocked_host?(host) do
    host = host |> String.downcase() |> String.trim_trailing(".")

    host == "localhost" or String.ends_with?(host, [".localhost", ".local"]) or
      case :inet.parse_address(String.to_charlist(host)) do
        {:ok, ip} -> blocked_ip?(ip)
        {:error, _} -> false
      end
  end

  # IPv4: unspecified/"this network", private, loopback, CGNAT, link-local,
  # IETF protocol assignments (192.0.0.0/24), documentation (TEST-NET-1/2/3),
  # benchmarking (198.18.0.0/15), multicast and reserved (224.0.0.0 and
  # above, which covers 240.0.0.0/4).
  defp blocked_ip?({a, b, c, _d}) do
    a in [0, 10, 127] or a >= 224 or (a == 100 and b in 64..127) or
      (a == 169 and b == 254) or (a == 172 and b in 16..31) or (a == 192 and b == 168) or
      {a, b, c} in [{192, 0, 0}, {192, 0, 2}, {198, 51, 100}, {203, 0, 113}] or
      (a == 198 and b in 18..19)
  end

  # IPv4-mapped (::ffff:a.b.c.d) and IPv4-compatible (::a.b.c.d) IPv6;
  # `::` and `::1` land here as 0.0.0.0/0.0.0.1, both blocked.
  defp blocked_ip?({0, 0, 0, 0, 0, prefix, hi, lo}) when prefix in [0, 0xFFFF],
    do: blocked_ip?({hi >>> 8, hi &&& 0xFF, lo >>> 8, lo &&& 0xFF})

  # NAT64 (64:ff9b::/96) embeds an IPv4 address the gateway connects to.
  defp blocked_ip?({0x64, 0xFF9B, 0, 0, 0, 0, _hi, _lo}), do: true

  # IPv6: link-local fe80::/10, unique-local fc00::/7, multicast ff00::/8.
  defp blocked_ip?({first, _, _, _, _, _, _, _}) do
    (first &&& 0xFFC0) == 0xFE80 or (first &&& 0xFE00) == 0xFC00 or first >= 0xFF00
  end

  defp check_robots(uri, opts, max_bytes) do
    robots_url = URI.to_string(%{uri | path: "/robots.txt", query: nil, fragment: nil})

    case get(robots_url, opts, max_bytes) do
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

  defp get(url, opts, max_bytes, redirects_left \\ @max_redirects) do
    with {:ok, uri} <- validate_url(url) do
      [url: url, headers: [{"user-agent", user_agent(opts)}], retry: :safe_transient]
      |> Keyword.merge(req_options(opts))
      |> Keyword.put(:redirect, false)
      |> HttpUtils.request_capped(max_bytes)
      |> case do
        {:ok, %Req.Response{status: status} = response} when status in @redirect_statuses ->
          follow_redirect(uri, response, opts, max_bytes, redirects_left)

        result ->
          handle_response(result)
      end
    end
  end

  defp follow_redirect(_uri, _response, _opts, _max_bytes, 0), do: {:error, :too_many_redirects}

  defp follow_redirect(uri, response, opts, max_bytes, redirects_left) do
    case Req.Response.get_header(response, "location") do
      [location | _] ->
        uri |> URI.merge(location) |> URI.to_string() |> get(opts, max_bytes, redirects_left - 1)

      [] ->
        handle_response({:ok, response})
    end
  end

  defp handle_response({:ok, %Req.Response{status: 200, body: body}}), do: {:ok, body}

  defp handle_response({:ok, %Req.Response{status: status, body: body}}),
    do: {:error, {:http_error, status, HttpUtils.truncate_body(body)}}

  defp handle_response({:error, reason}), do: {:error, reason}

  defp user_agent(opts),
    do: Keyword.get(opts, :user_agent, Equuleus.Config.fetch!(__MODULE__, :user_agent))

  defp req_options(opts), do: Equuleus.Config.req_options(__MODULE__, opts)
end
