defmodule Equuleus.EdgarTest do
  use ExUnit.Case, async: true

  alias Equuleus.Edgar

  test "pad_cik/1 zero-pads to 10 digits" do
    assert Edgar.pad_cik(1_045_810) == "0001045810"
    assert Edgar.pad_cik("320193") == "0000320193"
    assert Edgar.pad_cik("0001045810") == "0001045810"
  end

  test "submissions/2 fetches the company profile with a descriptive user-agent" do
    Req.Test.stub(Edgar, fn conn ->
      assert conn.request_path == "/submissions/CIK0001045810.json"
      assert Plug.Conn.get_req_header(conn, "user-agent") == ["Equuleus/test (test@example.com)"]

      Req.Test.json(conn, %{"cik" => "1045810", "name" => "NVIDIA CORP"})
    end)

    assert {:ok, %{"name" => "NVIDIA CORP"}} = Edgar.submissions("1045810")
  end

  test "company_facts/2 fetches structured XBRL facts" do
    Req.Test.stub(Edgar, fn conn ->
      assert conn.request_path == "/api/xbrl/companyfacts/CIK0001045810.json"
      Req.Test.json(conn, %{"cik" => 1_045_810, "facts" => %{}})
    end)

    assert {:ok, %{"facts" => %{}}} = Edgar.company_facts("1045810")
  end

  test "company_tickers/1 fetches the bulk ticker map" do
    Req.Test.stub(Edgar, fn conn ->
      assert conn.request_path == "/files/company_tickers.json"

      Req.Test.json(conn, %{
        "0" => %{"cik_str" => 1_045_810, "ticker" => "NVDA", "title" => "NVIDIA CORP"}
      })
    end)

    assert {:ok, %{"0" => %{"ticker" => "NVDA"}}} = Edgar.company_tickers()
  end

  test "surfaces non-200 responses as errors" do
    Req.Test.stub(Edgar, fn conn ->
      conn |> Plug.Conn.put_status(404) |> Req.Test.json(%{"error" => "not found"})
    end)

    assert {:error, {:http_error, 404, %{"error" => "not found"}}} =
             Edgar.submissions("9999999999")
  end

  test "truncates a large non-200 body instead of embedding the whole thing in the error tuple" do
    huge_body = String.duplicate("x", 10_000)

    Req.Test.stub(Edgar, fn conn ->
      conn
      |> Plug.Conn.put_resp_content_type("text/html")
      |> Plug.Conn.send_resp(500, huge_body)
    end)

    assert {:error, {:http_error, 500, body}} = Edgar.submissions("1045810")
    assert byte_size(body) < 10_000
    assert body =~ "truncated"
  end

  test "fetch_document/2 rejects bodies larger than :max_bytes" do
    huge_body = String.duplicate("x", 1_000)

    Req.Test.stub(Edgar, fn conn ->
      conn
      |> Plug.Conn.put_resp_content_type("text/html")
      |> Plug.Conn.send_resp(200, huge_body)
    end)

    assert {:error, {:body_too_large, 1000}} =
             Edgar.fetch_document("https://www.sec.gov/Archives/example.htm", max_bytes: 100)
  end

  test "fetch_document/2 aborts via into: when a streamed body exceeds :max_bytes" do
    # Chunked response exercises the streaming into: path (not a single
    # send_resp buffer). Req.Test still delivers one into: callback with the
    # accumulated body, but the capped helper must reject without returning
    # the oversized binary to the caller.
    Req.Test.stub(Edgar, fn conn ->
      conn = Plug.Conn.put_resp_content_type(conn, "text/html")
      conn = Plug.Conn.send_chunked(conn, 200)
      {:ok, conn} = Plug.Conn.chunk(conn, String.duplicate("a", 80))
      {:ok, conn} = Plug.Conn.chunk(conn, String.duplicate("b", 80))
      conn
    end)

    assert {:error, {:body_too_large, 160}} =
             Edgar.fetch_document("https://www.sec.gov/Archives/example.htm", max_bytes: 100)
  end

  test "fetch_document/2 returns an in-budget body" do
    Req.Test.stub(Edgar, fn conn ->
      conn
      |> Plug.Conn.put_resp_content_type("text/html")
      |> Plug.Conn.send_resp(200, "<html>ok</html>")
    end)

    assert {:ok, "<html>ok</html>"} =
             Edgar.fetch_document("https://www.sec.gov/Archives/example.htm", max_bytes: 100)
  end
end
