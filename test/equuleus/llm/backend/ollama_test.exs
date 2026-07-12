defmodule Equuleus.LLM.Backend.OllamaTest do
  use ExUnit.Case, async: true

  alias Equuleus.LLM.Backend.Ollama

  test "chat/2 normalizes a plain-text response" do
    Req.Test.stub(Ollama, fn conn ->
      assert conn.request_path == "/api/chat"

      Req.Test.json(conn, %{
        "message" => %{"role" => "assistant", "content" => "NVDA's FY2026 revenue was $130B."},
        "done_reason" => "stop",
        "prompt_eval_count" => 42,
        "eval_count" => 17
      })
    end)

    assert {:ok, response} = Ollama.chat([%{role: "user", content: "What was NVDA's revenue?"}])

    assert response.content == "NVDA's FY2026 revenue was $130B."
    assert response.tool_calls == []
    assert response.stop_reason == :end_turn
    assert response.input_tokens == 42
    assert response.output_tokens == 17
  end

  test "chat/2 normalizes a tool-call response" do
    Req.Test.stub(Ollama, fn conn ->
      Req.Test.json(conn, %{
        "message" => %{
          "role" => "assistant",
          "content" => "",
          "tool_calls" => [
            %{"function" => %{"name" => "get_financials", "arguments" => %{"ticker" => "NVDA"}}}
          ]
        },
        "done_reason" => "stop"
      })
    end)

    assert {:ok, response} = Ollama.chat([%{role: "user", content: "NVDA revenue?"}])

    assert response.stop_reason == :tool_use
    assert [%{name: "get_financials", input: %{"ticker" => "NVDA"}}] = response.tool_calls
  end

  test "chat/2 surfaces non-200 responses as errors" do
    Req.Test.stub(Ollama, fn conn ->
      conn |> Plug.Conn.put_status(500) |> Req.Test.json(%{"error" => "model not found"})
    end)

    assert {:error, {:http_error, 500, %{"error" => "model not found"}}} =
             Ollama.chat([%{role: "user", content: "hi"}])
  end

  test "embed/2 returns one vector per input" do
    Req.Test.stub(Ollama, fn conn ->
      assert conn.request_path == "/api/embed"
      Req.Test.json(conn, %{"embeddings" => [[0.1, 0.2], [0.3, 0.4]]})
    end)

    assert {:ok, [[0.1, 0.2], [0.3, 0.4]]} = Ollama.embed(["chunk one", "chunk two"])
  end

  test "stream_chat/4 is not implemented yet" do
    assert {:error, :not_implemented} = Ollama.stream_chat([], [], [], self())
  end
end
