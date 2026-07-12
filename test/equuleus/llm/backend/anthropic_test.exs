defmodule Equuleus.LLM.Backend.AnthropicTest do
  use ExUnit.Case, async: true

  alias Equuleus.LLM.Backend.Anthropic

  test "chat/2 sends auth headers and normalizes a plain-text response" do
    Req.Test.stub(Anthropic, fn conn ->
      assert conn.request_path == "/v1/messages"
      assert Plug.Conn.get_req_header(conn, "x-api-key") == ["test-api-key"]
      assert Plug.Conn.get_req_header(conn, "anthropic-version") == ["2023-06-01"]

      Req.Test.json(conn, %{
        "content" => [%{"type" => "text", "text" => "NVDA's FY2026 revenue was $130B."}],
        "stop_reason" => "end_turn",
        "usage" => %{"input_tokens" => 120, "output_tokens" => 30}
      })
    end)

    assert {:ok, response} =
             Anthropic.chat([%{role: "user", content: "What was NVDA's revenue?"}])

    assert response.content == "NVDA's FY2026 revenue was $130B."
    assert response.tool_calls == []
    assert response.stop_reason == :end_turn
    assert response.input_tokens == 120
    assert response.output_tokens == 30
  end

  test "chat/2 sends the system prompt with prompt caching enabled" do
    Req.Test.stub(Anthropic, fn conn ->
      {:ok, raw_body, conn} = Plug.Conn.read_body(conn)
      body = Jason.decode!(raw_body)

      assert body["system"] == [
               %{
                 "type" => "text",
                 "text" => "You are a financial assistant.",
                 "cache_control" => %{"type" => "ephemeral"}
               }
             ]

      Req.Test.json(conn, %{
        "content" => [%{"type" => "text", "text" => "ok"}],
        "stop_reason" => "end_turn",
        "usage" => %{"input_tokens" => 1, "output_tokens" => 1}
      })
    end)

    assert {:ok, _response} =
             Anthropic.chat([%{role: "user", content: "hi"}],
               system: "You are a financial assistant."
             )
  end

  test "chat/2 normalizes a tool-use response" do
    Req.Test.stub(Anthropic, fn conn ->
      Req.Test.json(conn, %{
        "content" => [
          %{"type" => "text", "text" => "Let me check."},
          %{
            "type" => "tool_use",
            "id" => "toolu_1",
            "name" => "get_financials",
            "input" => %{"ticker" => "NVDA"}
          }
        ],
        "stop_reason" => "tool_use",
        "usage" => %{"input_tokens" => 50, "output_tokens" => 10}
      })
    end)

    assert {:ok, response} = Anthropic.chat([%{role: "user", content: "NVDA revenue?"}])

    assert response.content == "Let me check."
    assert response.stop_reason == :tool_use

    assert [%{id: "toolu_1", name: "get_financials", input: %{"ticker" => "NVDA"}}] =
             response.tool_calls
  end

  test "chat/2 maps refusal and pause_turn stop reasons" do
    for {raw, expected} <- [{"refusal", :refusal}, {"pause_turn", :pause_turn}, {"weird", :error}] do
      Req.Test.stub(Anthropic, fn conn ->
        Req.Test.json(conn, %{
          "content" => [],
          "stop_reason" => raw,
          "usage" => %{"input_tokens" => 1, "output_tokens" => 1}
        })
      end)

      assert {:ok, %{stop_reason: ^expected}} = Anthropic.chat([%{role: "user", content: "hi"}])
    end
  end

  test "chat/2 surfaces non-200 responses as errors" do
    Req.Test.stub(Anthropic, fn conn ->
      conn
      |> Plug.Conn.put_status(401)
      |> Req.Test.json(%{"error" => %{"message" => "invalid x-api-key"}})
    end)

    assert {:error, {:http_error, 401, %{"error" => %{"message" => "invalid x-api-key"}}}} =
             Anthropic.chat([%{role: "user", content: "hi"}])
  end

  test "chat/2 errors without hitting the network when the API key is missing" do
    assert {:error, :missing_api_key} =
             Anthropic.chat([%{role: "user", content: "hi"}], api_key: nil)
  end

  test "embed/2 is not supported by Anthropic" do
    assert {:error, :not_supported} = Anthropic.embed(["some text"])
  end

  test "stream_chat/4 is not implemented yet" do
    assert {:error, :not_implemented} = Anthropic.stream_chat([], [], [], self())
  end
end
