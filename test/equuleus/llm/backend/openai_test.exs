defmodule Equuleus.LLM.Backend.OpenAITest do
  use ExUnit.Case, async: true

  alias Equuleus.LLM.Backend.OpenAI

  test "chat/2 sends auth headers and normalizes a plain-text response" do
    Req.Test.stub(OpenAI, fn conn ->
      assert conn.request_path == "/v1/chat/completions"
      assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer test-api-key"]

      Req.Test.json(conn, %{
        "choices" => [
          %{
            "message" => %{"role" => "assistant", "content" => "NVDA's FY2026 revenue was $130B."},
            "finish_reason" => "stop"
          }
        ],
        "usage" => %{"prompt_tokens" => 120, "completion_tokens" => 30}
      })
    end)

    assert {:ok, response} =
             OpenAI.chat([%{role: "user", content: "What was NVDA's revenue?"}])

    assert response.content == "NVDA's FY2026 revenue was $130B."
    assert response.tool_calls == []
    assert response.stop_reason == :end_turn
    assert response.input_tokens == 120
    assert response.output_tokens == 30
  end

  test "chat/2 normalizes a tool-call response" do
    Req.Test.stub(OpenAI, fn conn ->
      Req.Test.json(conn, %{
        "choices" => [
          %{
            "message" => %{
              "role" => "assistant",
              "content" => nil,
              "tool_calls" => [
                %{
                  "id" => "call_1",
                  "type" => "function",
                  "function" => %{
                    "name" => "get_financials",
                    "arguments" => Jason.encode!(%{"ticker" => "NVDA"})
                  }
                }
              ]
            },
            "finish_reason" => "tool_calls"
          }
        ],
        "usage" => %{"prompt_tokens" => 50, "completion_tokens" => 10}
      })
    end)

    assert {:ok, response} = OpenAI.chat([%{role: "user", content: "NVDA revenue?"}])

    assert response.content == nil
    assert response.stop_reason == :tool_use

    assert [%{id: "call_1", name: "get_financials", input: %{"ticker" => "NVDA"}}] =
             response.tool_calls
  end

  test "chat/2 maps finish reasons to the shared stop_reason set" do
    for {raw, expected} <- [
          {"stop", :end_turn},
          {"length", :max_tokens},
          {"content_filter", :refusal},
          {"weird", :error}
        ] do
      Req.Test.stub(OpenAI, fn conn ->
        Req.Test.json(conn, %{
          "choices" => [
            %{"message" => %{"role" => "assistant", "content" => ""}, "finish_reason" => raw}
          ],
          "usage" => %{"prompt_tokens" => 1, "completion_tokens" => 1}
        })
      end)

      assert {:ok, %{stop_reason: ^expected}} = OpenAI.chat([%{role: "user", content: "hi"}])
    end
  end

  test "chat/2 surfaces non-200 responses as errors" do
    Req.Test.stub(OpenAI, fn conn ->
      conn
      |> Plug.Conn.put_status(401)
      |> Req.Test.json(%{"error" => %{"message" => "invalid api key"}})
    end)

    assert {:error, {:http_error, 401, %{"error" => %{"message" => "invalid api key"}}}} =
             OpenAI.chat([%{role: "user", content: "hi"}])
  end

  test "chat/2 errors without hitting the network when the API key is missing" do
    assert {:error, :missing_api_key} =
             OpenAI.chat([%{role: "user", content: "hi"}], api_key: nil)
  end

  test "chat/2 returns unexpected_response for an unrecognized 200 body" do
    Req.Test.stub(OpenAI, fn conn ->
      Req.Test.json(conn, %{"unexpected" => true})
    end)

    assert {:error, {:unexpected_response, %{"unexpected" => true}}} =
             OpenAI.chat([%{role: "user", content: "hi"}])
  end

  test "chat/2 returns missing_config when no chat model is configured" do
    assert {:error, :missing_config} =
             OpenAI.chat([%{role: "user", content: "hi"}], model: nil)
  end

  test "chat/2 reports a decode error instead of crashing on malformed tool call arguments" do
    Req.Test.stub(OpenAI, fn conn ->
      Req.Test.json(conn, %{
        "choices" => [
          %{
            "message" => %{
              "role" => "assistant",
              "content" => nil,
              "tool_calls" => [
                %{
                  "id" => "call_1",
                  "type" => "function",
                  "function" => %{"name" => "get_financials", "arguments" => "{not valid json"}
                }
              ]
            },
            "finish_reason" => "tool_calls"
          }
        ],
        "usage" => %{"prompt_tokens" => 1, "completion_tokens" => 1}
      })
    end)

    assert {:error, {:decode_error, _reason}} = OpenAI.chat([%{role: "user", content: "hi"}])
  end

  test "embed/2 returns one vector per input, sorted by response index" do
    Req.Test.stub(OpenAI, fn conn ->
      assert conn.request_path == "/v1/embeddings"

      Req.Test.json(conn, %{
        "data" => [
          %{"index" => 1, "embedding" => [0.3, 0.4]},
          %{"index" => 0, "embedding" => [0.1, 0.2]}
        ]
      })
    end)

    assert {:ok, [[0.1, 0.2], [0.3, 0.4]]} = OpenAI.embed(["chunk one", "chunk two"])
  end

  test "embed/2 errors without hitting the network when the API key is missing" do
    assert {:error, :missing_api_key} = OpenAI.embed(["hi"], api_key: nil)
  end

  defp sse(events) do
    Enum.map_join(events, "", fn event -> "data: #{Jason.encode!(event)}\n\n" end)
  end

  test "stream_chat/4 streams text deltas then a final normalized response" do
    body =
      sse([
        %{choices: [%{delta: %{role: "assistant", content: "Hello"}, finish_reason: nil}]},
        %{choices: [%{delta: %{content: " world"}, finish_reason: nil}]},
        %{
          choices: [%{delta: %{}, finish_reason: "stop"}],
          usage: %{prompt_tokens: 50, completion_tokens: 5}
        }
      ]) <> "data: [DONE]\n\n"

    Req.Test.stub(OpenAI, fn conn ->
      assert conn.request_path == "/v1/chat/completions"
      Plug.Conn.send_resp(conn, 200, body)
    end)

    assert {:ok, ref, _task_pid} =
             OpenAI.stream_chat([%{role: "user", content: "hi"}], [], [], self())

    assert_receive {:llm_stream_delta, ^ref, "Hello"}
    assert_receive {:llm_stream_delta, ^ref, " world"}

    assert_receive {:llm_stream_end, ^ref, response}
    assert response.content == "Hello world"
    assert response.tool_calls == []
    assert response.stop_reason == :end_turn
    assert response.input_tokens == 50
    assert response.output_tokens == 5
  end

  test "stream_chat/4 accumulates a streamed tool call across argument delta chunks" do
    body =
      sse([
        %{
          choices: [
            %{
              delta: %{
                tool_calls: [
                  %{
                    index: 0,
                    id: "call_1",
                    type: "function",
                    function: %{name: "get_financials", arguments: ""}
                  }
                ]
              },
              finish_reason: nil
            }
          ]
        },
        %{
          choices: [
            %{
              delta: %{tool_calls: [%{index: 0, function: %{arguments: "{\"ticker\":"}}]},
              finish_reason: nil
            }
          ]
        },
        %{
          choices: [
            %{
              delta: %{tool_calls: [%{index: 0, function: %{arguments: "\"NVDA\"}"}}]},
              finish_reason: "tool_calls"
            }
          ],
          usage: %{prompt_tokens: 50, completion_tokens: 10}
        }
      ])

    Req.Test.stub(OpenAI, fn conn -> Plug.Conn.send_resp(conn, 200, body) end)

    assert {:ok, ref, _task_pid} =
             OpenAI.stream_chat([%{role: "user", content: "NVDA revenue?"}], [], [], self())

    assert_receive {:llm_stream_end, ^ref, response}
    assert response.stop_reason == :tool_use

    assert [%{id: "call_1", name: "get_financials", input: %{"ticker" => "NVDA"}}] =
             response.tool_calls
  end

  test "stream_chat/4 surfaces non-200 responses as an error" do
    Req.Test.stub(OpenAI, fn conn ->
      conn
      |> Plug.Conn.put_status(401)
      |> Req.Test.json(%{"error" => %{"message" => "invalid api key"}})
    end)

    assert {:ok, ref, _task_pid} =
             OpenAI.stream_chat([%{role: "user", content: "hi"}], [], [], self())

    assert_receive {:llm_stream_error, ^ref,
                    {:http_error, 401, %{"error" => %{"message" => "invalid api key"}}}}
  end

  test "stream_chat/4 errors without hitting the network when the API key is missing" do
    assert {:error, :missing_api_key} =
             OpenAI.stream_chat([%{role: "user", content: "hi"}], [], [api_key: nil], self())
  end

  test "stream_chat/4 reports a decode error instead of crashing on a malformed SSE event" do
    body = "data: {not valid json\n\n"

    Req.Test.stub(OpenAI, fn conn -> Plug.Conn.send_resp(conn, 200, body) end)

    assert {:ok, ref, _task_pid} =
             OpenAI.stream_chat([%{role: "user", content: "hi"}], [], [], self())

    assert_receive {:llm_stream_error, ^ref, {:decode_error, _reason}}
    refute_received {:llm_stream_end, ^ref, _response}
  end

  test "stream_chat/4 surfaces a mid-stream error event as a provider error" do
    body =
      sse([
        %{choices: [%{delta: %{content: "Half"}}]},
        %{error: %{message: "Rate limit reached", type: "rate_limit_error"}}
      ])

    Req.Test.stub(OpenAI, fn conn -> Plug.Conn.send_resp(conn, 200, body) end)

    assert {:ok, ref, _task_pid} =
             OpenAI.stream_chat([%{role: "user", content: "hi"}], [], [], self())

    assert_receive {:llm_stream_error, ^ref,
                    {:provider_error, %{"error" => %{"message" => "Rate limit reached"}}}}

    refute_received {:llm_stream_end, ^ref, _response}
  end

  test "config_spec/0 and capabilities/0 describe the backend" do
    assert [%{key: :api_key, type: :secret} | _] = OpenAI.config_spec()
    assert :chat in OpenAI.capabilities()
    assert :embeddings in OpenAI.capabilities()
  end

  test "test_connection/1 succeeds when the configured credentials work" do
    Req.Test.stub(OpenAI, fn conn ->
      Req.Test.json(conn, %{
        "choices" => [
          %{"message" => %{"role" => "assistant", "content" => "pong"}, "finish_reason" => "stop"}
        ],
        "usage" => %{"prompt_tokens" => 1, "completion_tokens" => 1}
      })
    end)

    assert {:ok, _info} = OpenAI.test_connection()
  end

  test "test_connection/1 surfaces an error when the credentials don't work" do
    Req.Test.stub(OpenAI, fn conn ->
      conn |> Plug.Conn.put_status(401) |> Req.Test.json(%{"error" => %{"message" => "bad key"}})
    end)

    assert {:error, {:http_error, 401, _body}} = OpenAI.test_connection()
  end

  test "encode_messages/1 sends tool call arguments as a JSON string with the call id" do
    history = [
      %{
        role: :assistant,
        content: nil,
        content_blocks: [
          %{
            "type" => "tool_use",
            "id" => "call_1",
            "name" => "get_financials",
            "input" => %{"t" => "X"}
          }
        ]
      },
      %{
        role: :tool,
        content: nil,
        content_blocks: [%{"type" => "tool_result", "tool_use_id" => "call_1", "content" => "{}"}]
      }
    ]

    assert OpenAI.encode_messages(history) == [
             %{
               role: "assistant",
               content: nil,
               tool_calls: [
                 %{
                   id: "call_1",
                   type: "function",
                   function: %{name: "get_financials", arguments: ~s({"t":"X"})}
                 }
               ]
             },
             %{role: "tool", tool_call_id: "call_1", content: "{}"}
           ]

    tool = %{name: "t", description: "d", parameters: %{"type" => "object"}}

    assert OpenAI.encode_tools([tool]) == [
             %{
               type: "function",
               function: %{name: "t", description: "d", parameters: %{"type" => "object"}}
             }
           ]
  end
end
