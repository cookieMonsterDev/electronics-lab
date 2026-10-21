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

  test "config_spec/0 and capabilities/0 describe the backend" do
    assert [%{key: :api_key, type: :secret} | _] = Anthropic.config_spec()
    assert Enum.any?(Anthropic.config_spec(), &(&1.key == :chat_model))
    refute Enum.any?(Anthropic.config_spec(), &(&1.key == :default_model))
    assert :chat in Anthropic.capabilities()
    refute :embeddings in Anthropic.capabilities()
  end

  test "chat/2 returns unexpected_response for an unrecognized 200 body" do
    Req.Test.stub(Anthropic, fn conn ->
      Req.Test.json(conn, %{"unexpected" => true})
    end)

    assert {:error, {:unexpected_response, %{"unexpected" => true}}} =
             Anthropic.chat([%{role: "user", content: "hi"}])
  end

  test "chat/2 returns missing_config when no chat model is configured" do
    assert {:error, :missing_config} =
             Anthropic.chat([%{role: "user", content: "hi"}], model: nil)
  end

  test "test_connection/1 succeeds when the configured credentials work" do
    Req.Test.stub(Anthropic, fn conn ->
      Req.Test.json(conn, %{
        "content" => [%{"type" => "text", "text" => "pong"}],
        "stop_reason" => "end_turn",
        "usage" => %{"input_tokens" => 1, "output_tokens" => 1}
      })
    end)

    assert {:ok, _info} = Anthropic.test_connection()
  end

  test "test_connection/1 surfaces an error when the credentials don't work" do
    Req.Test.stub(Anthropic, fn conn ->
      conn |> Plug.Conn.put_status(401) |> Req.Test.json(%{"error" => %{"message" => "bad key"}})
    end)

    assert {:error, {:http_error, 401, _body}} = Anthropic.test_connection()
  end

  defp sse(events) do
    Enum.map_join(events, "", fn {event, data} ->
      "event: #{event}\ndata: #{Jason.encode!(data)}\n\n"
    end)
  end

  test "stream_chat/4 streams text deltas then a final normalized response" do
    body =
      sse([
        {"message_start", %{type: "message_start", message: %{usage: %{input_tokens: 50}}}},
        {"content_block_start",
         %{
           type: "content_block_start",
           index: 0,
           content_block: %{type: "text", text: ""}
         }},
        {"content_block_delta",
         %{type: "content_block_delta", index: 0, delta: %{type: "text_delta", text: "Hello"}}},
        {"content_block_delta",
         %{type: "content_block_delta", index: 0, delta: %{type: "text_delta", text: " world"}}},
        {"content_block_stop", %{type: "content_block_stop", index: 0}},
        {"message_delta",
         %{type: "message_delta", delta: %{stop_reason: "end_turn"}, usage: %{output_tokens: 5}}},
        {"message_stop", %{type: "message_stop"}}
      ])

    Req.Test.stub(Anthropic, fn conn ->
      assert conn.request_path == "/v1/messages"
      Plug.Conn.send_resp(conn, 200, body)
    end)

    assert {:ok, ref, _task_pid} =
             Anthropic.stream_chat([%{role: "user", content: "hi"}], [], [], self())

    assert_receive {:llm_stream_delta, ^ref, "Hello"}
    assert_receive {:llm_stream_delta, ^ref, " world"}

    assert_receive {:llm_stream_end, ^ref, response}
    assert response.content == "Hello world"
    assert response.tool_calls == []
    assert response.stop_reason == :end_turn
    assert response.input_tokens == 50
    assert response.output_tokens == 5
  end

  test "stream_chat/4 accumulates a streamed tool call across input_json_delta chunks" do
    body =
      sse([
        {"message_start", %{type: "message_start", message: %{usage: %{input_tokens: 50}}}},
        {"content_block_start",
         %{type: "content_block_start", index: 0, content_block: %{type: "text", text: ""}}},
        {"content_block_delta",
         %{
           type: "content_block_delta",
           index: 0,
           delta: %{type: "text_delta", text: "Let me check."}
         }},
        {"content_block_stop", %{type: "content_block_stop", index: 0}},
        {"content_block_start",
         %{
           type: "content_block_start",
           index: 1,
           content_block: %{type: "tool_use", id: "toolu_1", name: "get_financials"}
         }},
        {"content_block_delta",
         %{
           type: "content_block_delta",
           index: 1,
           delta: %{type: "input_json_delta", partial_json: "{\"ticker\":"}
         }},
        {"content_block_delta",
         %{
           type: "content_block_delta",
           index: 1,
           delta: %{type: "input_json_delta", partial_json: "\"NVDA\"}"}
         }},
        {"content_block_stop", %{type: "content_block_stop", index: 1}},
        {"message_delta",
         %{
           type: "message_delta",
           delta: %{stop_reason: "tool_use"},
           usage: %{output_tokens: 10}
         }},
        {"message_stop", %{type: "message_stop"}}
      ])

    Req.Test.stub(Anthropic, fn conn -> Plug.Conn.send_resp(conn, 200, body) end)

    assert {:ok, ref, _task_pid} =
             Anthropic.stream_chat([%{role: "user", content: "NVDA revenue?"}], [], [], self())

    assert_receive {:llm_stream_delta, ^ref, "Let me check."}
    assert_receive {:llm_stream_end, ^ref, response}

    assert response.content == "Let me check."
    assert response.stop_reason == :tool_use

    assert [%{id: "toolu_1", name: "get_financials", input: %{"ticker" => "NVDA"}}] =
             response.tool_calls
  end

  test "stream_chat/4 sends the system prompt with prompt caching enabled" do
    body =
      sse([
        {"message_start", %{type: "message_start", message: %{usage: %{input_tokens: 1}}}},
        {"message_delta",
         %{type: "message_delta", delta: %{stop_reason: "end_turn"}, usage: %{output_tokens: 1}}},
        {"message_stop", %{type: "message_stop"}}
      ])

    Req.Test.stub(Anthropic, fn conn ->
      {:ok, raw_body, conn} = Plug.Conn.read_body(conn)
      request_body = Jason.decode!(raw_body)

      assert request_body["system"] == [
               %{
                 "type" => "text",
                 "text" => "You are a financial assistant.",
                 "cache_control" => %{"type" => "ephemeral"}
               }
             ]

      Plug.Conn.send_resp(conn, 200, body)
    end)

    assert {:ok, ref, _task_pid} =
             Anthropic.stream_chat(
               [%{role: "user", content: "hi"}],
               [],
               [system: "You are a financial assistant."],
               self()
             )

    assert_receive {:llm_stream_end, ^ref, _response}
  end

  test "stream_chat/4 surfaces non-200 responses as an error" do
    Req.Test.stub(Anthropic, fn conn ->
      conn
      |> Plug.Conn.put_status(401)
      |> Req.Test.json(%{"error" => %{"message" => "invalid x-api-key"}})
    end)

    assert {:ok, ref, _task_pid} =
             Anthropic.stream_chat([%{role: "user", content: "hi"}], [], [], self())

    assert_receive {:llm_stream_error, ^ref,
                    {:http_error, 401, %{"error" => %{"message" => "invalid x-api-key"}}}}
  end

  test "stream_chat/4 errors without hitting the network when the API key is missing" do
    assert {:error, :missing_api_key} =
             Anthropic.stream_chat([%{role: "user", content: "hi"}], [], [api_key: nil], self())
  end

  test "stream_chat/4 reports a decode error instead of crashing on a malformed SSE event" do
    body = "event: content_block_delta\ndata: {not valid json\n\n"

    Req.Test.stub(Anthropic, fn conn -> Plug.Conn.send_resp(conn, 200, body) end)

    assert {:ok, ref, _task_pid} =
             Anthropic.stream_chat([%{role: "user", content: "hi"}], [], [], self())

    assert_receive {:llm_stream_error, ^ref, {:decode_error, _reason}}
    refute_received {:llm_stream_end, ^ref, _response}
  end

  test "stream_chat/4 reports a decode error instead of crashing on a malformed streamed tool call" do
    body =
      sse([
        {"content_block_start",
         %{
           type: "content_block_start",
           index: 0,
           content_block: %{type: "tool_use", id: "toolu_1", name: "get_financials"}
         }},
        {"content_block_delta",
         %{
           type: "content_block_delta",
           index: 0,
           delta: %{type: "input_json_delta", partial_json: "{not valid json"}
         }},
        {"message_delta",
         %{type: "message_delta", delta: %{stop_reason: "tool_use"}, usage: %{output_tokens: 1}}},
        {"message_stop", %{type: "message_stop"}}
      ])

    Req.Test.stub(Anthropic, fn conn -> Plug.Conn.send_resp(conn, 200, body) end)

    assert {:ok, ref, _task_pid} =
             Anthropic.stream_chat([%{role: "user", content: "hi"}], [], [], self())

    assert_receive {:llm_stream_error, ^ref, {:decode_error, _reason}}
    refute_received {:llm_stream_end, ^ref, _response}
  end

  defp stream_result(body, opts \\ []) do
    test_pid = self()

    Req.Test.stub(Anthropic, fn conn ->
      {:ok, raw_body, conn} = Plug.Conn.read_body(conn)
      send(test_pid, {:request_body, Jason.decode!(raw_body)})
      Plug.Conn.send_resp(conn, 200, body)
    end)

    assert {:ok, ref, _task_pid} =
             Anthropic.stream_chat([%{role: "user", content: "hi"}], [], opts, self())

    assert_receive {:request_body, request_body}

    receive do
      {:llm_stream_end, ^ref, response} -> {:ok, response, request_body}
      {:llm_stream_error, ^ref, reason} -> {:error, reason}
    after
      1000 -> flunk("no stream result")
    end
  end

  test "stream_chat/4 reports :error, not :end_turn, when the stream ends without a stop reason" do
    body =
      sse([
        {"message_start", %{type: "message_start", message: %{usage: %{input_tokens: 5}}}},
        {"content_block_start",
         %{type: "content_block_start", index: 0, content_block: %{type: "text", text: "Half"}}}
      ])

    assert {:ok, response, _request} = stream_result(body)
    assert response.content == "Half"
    assert response.stop_reason == :error
  end

  test "stream_chat/4 surfaces an SSE error event as a stream error" do
    error = %{type: "error", error: %{type: "overloaded_error", message: "Overloaded"}}

    body =
      sse([
        {"message_start", %{type: "message_start", message: %{usage: %{input_tokens: 5}}}},
        {"error", error}
      ])

    assert {:error, {:provider_error, %{"error" => %{"message" => "Overloaded"}}}} =
             stream_result(body)
  end

  test "stream_chat/4 captures thinking blocks with their signature and counts cached tokens" do
    body =
      sse([
        {"message_start",
         %{
           type: "message_start",
           message: %{
             usage: %{
               input_tokens: 10,
               cache_creation_input_tokens: 100,
               cache_read_input_tokens: 1000
             }
           }
         }},
        {"content_block_start",
         %{
           type: "content_block_start",
           index: 0,
           content_block: %{type: "thinking", thinking: ""}
         }},
        {"content_block_delta",
         %{
           type: "content_block_delta",
           index: 0,
           delta: %{type: "thinking_delta", thinking: "Hm"}
         }},
        {"content_block_delta",
         %{
           type: "content_block_delta",
           index: 0,
           delta: %{type: "signature_delta", signature: "s1"}
         }},
        {"content_block_start",
         %{
           type: "content_block_start",
           index: 1,
           content_block: %{type: "redacted_thinking", data: "opaque"}
         }},
        {"content_block_start",
         %{type: "content_block_start", index: 2, content_block: %{type: "text", text: "Hi"}}},
        {"message_delta",
         %{type: "message_delta", delta: %{stop_reason: "end_turn"}, usage: %{output_tokens: 7}}}
      ])

    assert {:ok, response, _request} = stream_result(body)
    assert response.content == "Hi"
    assert response.stop_reason == :end_turn
    assert response.input_tokens == 1110

    assert response.thinking_blocks == [
             %{"type" => "thinking", "thinking" => "Hm", "signature" => "s1"},
             %{"type" => "redacted_thinking", "data" => "opaque"}
           ]
  end

  test "stream_chat/4 sends max_tokens as an integer, falling back to the default on garbage" do
    body =
      sse([
        {"message_delta",
         %{type: "message_delta", delta: %{stop_reason: "end_turn"}, usage: %{output_tokens: 1}}}
      ])

    assert {:ok, _response, %{"max_tokens" => 4096}} = stream_result(body, max_tokens: " 4096 ")
    assert {:ok, _response, %{"max_tokens" => 16_000}} = stream_result(body, max_tokens: "lots")
    assert {:ok, _response, %{"max_tokens" => 16_000}} = stream_result(body, max_tokens: "")
    assert {:ok, _response, %{"max_tokens" => 2048}} = stream_result(body, max_tokens: 2048)
  end

  test "encode_messages/1 replays thinking blocks first and encodes tool turns" do
    thinking = %{"type" => "thinking", "thinking" => "Hm", "signature" => "s1"}

    history = [
      %{role: :user, content: "hi", content_blocks: []},
      %{
        role: :assistant,
        content: "Let me check.",
        content_blocks: [
          thinking,
          %{"type" => "tool_use", "id" => "toolu_1", "name" => "list_companies", "input" => %{}}
        ]
      },
      %{
        role: :tool,
        content: nil,
        content_blocks: [
          %{"type" => "tool_result", "tool_use_id" => "toolu_1", "content" => "{}"}
        ]
      }
    ]

    assert Anthropic.encode_messages(history) == [
             %{role: "user", content: "hi"},
             %{
               role: "assistant",
               content: [
                 thinking,
                 %{type: "text", text: "Let me check."},
                 %{type: "tool_use", id: "toolu_1", name: "list_companies", input: %{}}
               ]
             },
             %{
               role: "user",
               content: [%{type: "tool_result", tool_use_id: "toolu_1", content: "{}"}]
             }
           ]
  end
end
