defmodule Equuleus.ScraperTest do
  use ExUnit.Case, async: true

  alias Equuleus.Scraper

  defp article_html do
    """
    <html>
      <head><script>var x = 1;</script></head>
      <body>
        <nav>Home | About</nav>
        <header>Site Header</header>
        <article><p>The article body text.</p></article>
        <footer>Site Footer</footer>
      </body>
    </html>
    """
  end

  test "fetch_article/2 extracts readable text, dropping script/nav/header/footer" do
    Req.Test.stub(Scraper, fn conn ->
      if String.ends_with?(conn.request_path, "robots.txt") do
        Plug.Conn.send_resp(conn, 404, "not found")
      else
        conn
        |> Plug.Conn.put_resp_content_type("text/html")
        |> Plug.Conn.send_resp(200, article_html())
      end
    end)

    assert {:ok, text} = Scraper.fetch_article("https://example.com/article")
    assert text =~ "The article body text."
    refute text =~ "var x = 1"
    refute text =~ "Home | About"
    refute text =~ "Site Header"
    refute text =~ "Site Footer"
  end

  test "fetch_article/2 is blocked by a blanket robots.txt disallow" do
    Req.Test.stub(Scraper, fn conn ->
      if String.ends_with?(conn.request_path, "robots.txt") do
        Plug.Conn.send_resp(conn, 200, "User-agent: *\nDisallow: /\n")
      else
        conn
        |> Plug.Conn.put_resp_content_type("text/html")
        |> Plug.Conn.send_resp(200, article_html())
      end
    end)

    assert {:error, :disallowed_by_robots_txt} =
             Scraper.fetch_article("https://example.com/article")
  end

  test "fetch_article/2 allows paths outside a scoped robots.txt disallow" do
    Req.Test.stub(Scraper, fn conn ->
      if String.ends_with?(conn.request_path, "robots.txt") do
        Plug.Conn.send_resp(conn, 200, "User-agent: *\nDisallow: /private\n")
      else
        conn
        |> Plug.Conn.put_resp_content_type("text/html")
        |> Plug.Conn.send_resp(200, article_html())
      end
    end)

    assert {:ok, _text} = Scraper.fetch_article("https://example.com/article")
  end

  test "fetch_article/2 returns an error on a non-200 page response" do
    Req.Test.stub(Scraper, fn conn ->
      if String.ends_with?(conn.request_path, "robots.txt") do
        Plug.Conn.send_resp(conn, 404, "not found")
      else
        Plug.Conn.send_resp(conn, 500, "server error")
      end
    end)

    assert {:error, {:http_error, 500, _body}} =
             Scraper.fetch_article("https://example.com/article")
  end

  test "truncates a large non-200 body instead of embedding the whole thing in the error tuple" do
    huge_body = String.duplicate("x", 10_000)

    Req.Test.stub(Scraper, fn conn ->
      if String.ends_with?(conn.request_path, "robots.txt") do
        Plug.Conn.send_resp(conn, 404, "not found")
      else
        Plug.Conn.send_resp(conn, 500, huge_body)
      end
    end)

    assert {:error, {:http_error, 500, body}} =
             Scraper.fetch_article("https://example.com/article")

    assert byte_size(body) < 10_000
    assert body =~ "truncated"
  end

  test "fetch_article/2 rejects bodies larger than :max_bytes" do
    huge_body = String.duplicate("x", 1_000)

    Req.Test.stub(Scraper, fn conn ->
      if String.ends_with?(conn.request_path, "robots.txt") do
        Plug.Conn.send_resp(conn, 404, "not found")
      else
        conn
        |> Plug.Conn.put_resp_content_type("text/html")
        |> Plug.Conn.send_resp(200, huge_body)
      end
    end)

    assert {:error, {:body_too_large, 1000}} =
             Scraper.fetch_article("https://example.com/article", max_bytes: 100)
  end

  test "fetch_article/2 matches robots.txt disallow paths case-insensitively" do
    Req.Test.stub(Scraper, fn conn ->
      if String.ends_with?(conn.request_path, "robots.txt") do
        Plug.Conn.send_resp(conn, 200, "User-agent: *\nDisallow: /Private\n")
      else
        conn
        |> Plug.Conn.put_resp_content_type("text/html")
        |> Plug.Conn.send_resp(200, article_html())
      end
    end)

    assert {:error, :disallowed_by_robots_txt} =
             Scraper.fetch_article("https://example.com/private/secret")
  end

  test "fetch_article/2 does not raise on quirky HTML (keeps {:ok,_}|{:error,_} contract)" do
    Req.Test.stub(Scraper, fn conn ->
      if String.ends_with?(conn.request_path, "robots.txt") do
        Plug.Conn.send_resp(conn, 404, "not found")
      else
        conn
        |> Plug.Conn.put_resp_content_type("text/html")
        |> Plug.Conn.send_resp(200, "<<<not really html&&&")
      end
    end)

    assert {:ok, text} = Scraper.fetch_article("https://example.com/quirky")
    assert is_binary(text)
  end
end
