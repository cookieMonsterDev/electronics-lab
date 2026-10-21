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

  describe "outbound URL guard" do
    test "validate_url/1 rejects non-http schemes and local/private hosts" do
      for url <- [
            "file:///etc/passwd",
            "ftp://example.com/x",
            "example.com/no-scheme",
            "http://localhost:4000/",
            "http://api.localhost/",
            "http://printer.local/",
            "http://127.0.0.1/",
            "http://127.1/",
            "http://2130706433/",
            "http://0.0.0.0/",
            "http://10.1.2.3/",
            "http://172.16.0.1/",
            "http://192.168.1.1/",
            "http://169.254.169.254/latest/meta-data/",
            "http://[::1]/",
            "http://[::]/",
            "http://[fe80::1]/",
            "http://[fd00::1]/",
            "http://[::ffff:127.0.0.1]/",
            "http://[64:ff9b::7f00:1]/",
            "http://192.0.0.8/",
            "http://192.0.2.1/",
            "http://198.18.0.1/",
            "http://198.19.255.255/",
            "http://198.51.100.1/",
            "http://203.0.113.1/",
            "http://240.0.0.1/"
          ] do
        assert {:error, {:blocked_url, _reason}} = Scraper.validate_url(url), url
      end

      for url <- [
            "https://example.com/a",
            "http://93.184.216.34/",
            "http://[2606:4700::1]/",
            "http://192.0.3.1/",
            "http://198.20.0.1/"
          ] do
        assert {:ok, %URI{}} = Scraper.validate_url(url), url
      end
    end

    test "fetch_article/2 never sends a request to a blocked URL" do
      Req.Test.stub(Scraper, fn _conn -> flunk("blocked URL must not be fetched") end)

      assert {:error, {:blocked_url, :private_host}} =
               Scraper.fetch_article("http://169.254.169.254/latest/meta-data/")
    end

    test "fetch_article/2 follows redirects but re-checks each hop" do
      Req.Test.stub(Scraper, fn conn ->
        case conn.request_path do
          "/robots.txt" ->
            Plug.Conn.send_resp(conn, 404, "not found")

          "/moved" ->
            conn
            |> Plug.Conn.put_resp_header("location", "/article")
            |> Plug.Conn.send_resp(301, "")

          "/internal" ->
            conn
            |> Plug.Conn.put_resp_header("location", "http://127.0.0.1/admin")
            |> Plug.Conn.send_resp(302, "")

          "/article" ->
            Plug.Conn.send_resp(conn, 200, article_html())

          "/admin" ->
            flunk("redirect to a private host must not be followed")
        end
      end)

      assert {:ok, text} = Scraper.fetch_article("https://example.com/moved")
      assert text =~ "The article body text."

      assert {:error, {:blocked_url, :private_host}} =
               Scraper.fetch_article("https://example.com/internal")
    end

    test "fetch_article/2 caps redirect chains" do
      Req.Test.stub(Scraper, fn conn ->
        if conn.request_path == "/robots.txt" do
          Plug.Conn.send_resp(conn, 404, "not found")
        else
          conn
          |> Plug.Conn.put_resp_header("location", "/loop")
          |> Plug.Conn.send_resp(302, "")
        end
      end)

      assert {:error, :too_many_redirects} = Scraper.fetch_article("https://example.com/loop")
    end
  end
end
