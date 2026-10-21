defmodule Equuleus.LLM.Backend.GeminiTest do
  use ExUnit.Case, async: true

  alias Equuleus.LLM.Backend.Gemini

  test "chat/2 sends auth headers and normalizes a plain-text response" do
    Req.Test.stub(Gemini, fn conn ->
      assert conn.request_path == "/v1beta/models/gemini-3.5-flash:generateContent"
      assert Plug.Conn.get_req_header(conn, "x-goog-api-key") == ["test-api-key"]

      Req.Test.json(conn, %{
        "candidates" => [
          %{
            "content" => %{
              "role" => "model",
              "parts" => [%{"text" => "NVDA's FY2026 revenue was $130B."}]
            },
            "finishReason" => "STOP"
          }
        ],
        "usageMetadata" => %{"promptTokenCount" => 120, "candidatesTokenCount" => 30}
      })
    end)

    assert {:ok, response} =
             Gemini.chat([%{role: "user", parts: [%{text: "What was NVDA's revenue?"}]}])

    assert response.content == "NVDA's FY2026 revenue was $130B."
    assert response.tool_calls == []
    assert response.stop_reason == :end_turn
    assert response.input_tokens == 120
    assert response.output_tokens == 30
  end

  test "chat/2 sends the system prompt as systemInstruction" do
    Req.Test.stub(Gemini, fn conn ->
      {:ok, raw_body, conn} = Plug.Conn.read_body(conn)
      body = Jason.decode!(raw_body)

      assert body["systemInstruction"] == %{
               "parts" => [%{"text" => "You are a financial assistant."}]
             }

      Req.Test.json(conn, %{
        "candidates" => [
          %{"content" => %{"parts" => [%{"text" => "ok"}]}, "finishReason" => "STOP"}
        ],
        "usageMetadata" => %{"promptTokenCount" => 1, "candidatesTokenCount" => 1}
      })
    end)

    assert {:ok, _response} =
             Gemini.chat([%{role: "user", parts: [%{text: "hi"}]}],
               system: "You are a financial assistant."
             )
  end

  test "chat/2 normalizes a tool-call response" do
    Req.Test.stub(Gemini, fn conn ->
      Req.Test.json(conn, %{
        "candidates" => [
          %{
            "content" => %{
              "parts" => [
                %{"text" => "Let me check."},
                %{
                  "functionCall" => %{"name" => "get_financials", "args" => %{"ticker" => "NVDA"}},
                  "thoughtSignature" => "sig-chat"
                }
              ]
            },
            "finishReason" => "STOP"
          }
        ],
        "usageMetadata" => %{"promptTokenCount" => 50, "candidatesTokenCount" => 10}
      })
    end)

    assert {:ok, response} =
             Gemini.chat([%{role: "user", parts: [%{text: "NVDA revenue?"}]}])

    assert response.content == "Let me check."
    assert response.stop_reason == :tool_use

    assert [
             %{
               id: nil,
               name: "get_financials",
               input: %{"ticker" => "NVDA"},
               thought_signature: "sig-chat"
             }
           ] = response.tool_calls
  end

  test "chat/2 maps finish reasons to the shared stop_reason set" do
    for {raw, expected} <- [
          {"STOP", :end_turn},
          {"MAX_TOKENS", :max_tokens},
          {"SAFETY", :refusal},
          {"WEIRD", :error}
        ] do
      Req.Test.stub(Gemini, fn conn ->
        Req.Test.json(conn, %{
          "candidates" => [%{"content" => %{"parts" => []}, "finishReason" => raw}],
          "usageMetadata" => %{"promptTokenCount" => 1, "candidatesTokenCount" => 1}
        })
      end)

      assert {:ok, %{stop_reason: ^expected}} =
               Gemini.chat([%{role: "user", parts: [%{text: "hi"}]}])
    end
  end

  test "chat/2 normalizes a prompt-level block that has no candidates" do
    Req.Test.stub(Gemini, fn conn ->
      Req.Test.json(conn, %{
        "promptFeedback" => %{"blockReason" => "SAFETY"},
        "usageMetadata" => %{"promptTokenCount" => 5}
      })
    end)

    assert {:ok, response} = Gemini.chat([%{role: "user", parts: [%{text: "hi"}]}])
    assert response.content == nil
    assert response.stop_reason == :refusal
    assert response.input_tokens == 5
  end

  test "chat/2 surfaces non-200 responses as errors" do
    Req.Test.stub(Gemini, fn conn ->
      conn
      |> Plug.Conn.put_status(401)
      |> Req.Test.json(%{"error" => %{"message" => "invalid api key"}})
    end)

    assert {:error, {:http_error, 401, %{"error" => %{"message" => "invalid api key"}}}} =
             Gemini.chat([%{role: "user", parts: [%{text: "hi"}]}])
  end

  test "chat/2 errors without hitting the network when the API key is missing" do
    assert {:error, :missing_api_key} =
             Gemini.chat([%{role: "user", parts: [%{text: "hi"}]}], api_key: nil)
  end

  test "chat/2 returns missing_config when no chat model is configured" do
    assert {:error, :missing_config} =
             Gemini.chat([%{role: "user", parts: [%{text: "hi"}]}], model: nil)
  end

  test "embed/2 returns one vector per input in order" do
    Req.Test.stub(Gemini, fn conn ->
      assert conn.request_path == "/v1beta/models/gemini-embedding-001:batchEmbedContents"

      Req.Test.json(conn, %{
        "embeddings" => [%{"values" => [0.1, 0.2]}, %{"values" => [0.3, 0.4]}]
      })
    end)

    assert {:ok, [[0.1, 0.2], [0.3, 0.4]]} = Gemini.embed(["chunk one", "chunk two"])
  end

  test "embed/2 errors without hitting the network when the API key is missing" do
    assert {:error, :missing_api_key} = Gemini.embed(["hi"], api_key: nil)
  end

  defp sse(events) do
    Enum.map_join(events, "", fn event -> "data: #{Jason.encode!(event)}\n\n" end)
  end

  test "stream_chat/4 streams text deltas then a final normalized response" do
    body =
      sse([
        %{candidates: [%{content: %{role: "model", parts: [%{text: "Hello"}]}}]},
        %{candidates: [%{content: %{parts: [%{text: " world"}]}, finishReason: "STOP"}]},
        %{usageMetadata: %{promptTokenCount: 50, candidatesTokenCount: 5}}
      ])

    Req.Test.stub(Gemini, fn conn ->
      assert conn.request_path == "/v1beta/models/gemini-3.5-flash:streamGenerateContent"
      Plug.Conn.send_resp(conn, 200, body)
    end)

    assert {:ok, ref, _task_pid} =
             Gemini.stream_chat([%{role: "user", parts: [%{text: "hi"}]}], [], [], self())

    assert_receive {:llm_stream_delta, ^ref, "Hello"}
    assert_receive {:llm_stream_delta, ^ref, " world"}

    assert_receive {:llm_stream_end, ^ref, response}
    assert response.content == "Hello world"
    assert response.tool_calls == []
    assert response.stop_reason == :end_turn
    assert response.input_tokens == 50
    assert response.output_tokens == 5
  end

  test "stream_chat/4 ignores Gemini's trailing data: DONE terminator" do
    body =
      sse([
        %{
          candidates: [%{content: %{parts: [%{text: "Hi"}]}, finishReason: "STOP"}],
          usageMetadata: %{promptTokenCount: 1, candidatesTokenCount: 1}
        }
      ]) <> "data: DONE\n\n"

    Req.Test.stub(Gemini, fn conn -> Plug.Conn.send_resp(conn, 200, body) end)

    assert {:ok, ref, _task_pid} =
             Gemini.stream_chat([%{role: "user", parts: [%{text: "hi"}]}], [], [], self())

    assert_receive {:llm_stream_delta, ^ref, "Hi"}
    assert_receive {:llm_stream_end, ^ref, response}
    assert response.content == "Hi"
    refute_received {:llm_stream_error, ^ref, _}
  end

  test "stream_chat/4 parses Gemini CRLF-framed SSE events" do
    # Live Gemini frames events with `\r\n\r\n`. Without normalizing those
    # to `\n\n`, every `data:` payload is concatenated and Jason fails.
    body =
      "data: #{Jason.encode!(%{candidates: [%{content: %{parts: [%{text: "Hel"}]}}]})}\r\n\r\n" <>
        "data: #{Jason.encode!(%{candidates: [%{content: %{parts: [%{text: "lo"}]}, finishReason: "STOP"}], usageMetadata: %{promptTokenCount: 1, candidatesTokenCount: 1}})}\r\n\r\n"

    Req.Test.stub(Gemini, fn conn -> Plug.Conn.send_resp(conn, 200, body) end)

    assert {:ok, ref, _task_pid} =
             Gemini.stream_chat([%{role: "user", parts: [%{text: "hi"}]}], [], [], self())

    assert_receive {:llm_stream_delta, ^ref, "Hel"}
    assert_receive {:llm_stream_delta, ^ref, "lo"}
    assert_receive {:llm_stream_end, ^ref, response}
    assert response.content == "Hello"
    refute_received {:llm_stream_error, ^ref, _}
  end

  test "stream_chat/4 streams a function call" do
    body =
      sse([
        %{
          candidates: [
            %{
              content: %{
                role: "model",
                parts: [
                  %{
                    functionCall: %{name: "get_financials", args: %{ticker: "NVDA"}},
                    thoughtSignature: "sig-stream"
                  }
                ]
              },
              finishReason: "STOP"
            }
          ],
          usageMetadata: %{promptTokenCount: 50, candidatesTokenCount: 10}
        }
      ])

    Req.Test.stub(Gemini, fn conn -> Plug.Conn.send_resp(conn, 200, body) end)

    assert {:ok, ref, _task_pid} =
             Gemini.stream_chat(
               [%{role: "user", parts: [%{text: "NVDA revenue?"}]}],
               [],
               [],
               self()
             )

    assert_receive {:llm_stream_end, ^ref, response}
    assert response.stop_reason == :tool_use

    assert [
             %{
               id: nil,
               name: "get_financials",
               input: %{"ticker" => "NVDA"},
               thought_signature: "sig-stream"
             }
           ] = response.tool_calls
  end

  test "stream_chat/4 surfaces non-200 responses as an error" do
    Req.Test.stub(Gemini, fn conn ->
      conn
      |> Plug.Conn.put_status(401)
      |> Req.Test.json(%{"error" => %{"message" => "invalid api key"}})
    end)

    assert {:ok, ref, _task_pid} =
             Gemini.stream_chat([%{role: "user", parts: [%{text: "hi"}]}], [], [], self())

    assert_receive {:llm_stream_error, ^ref,
                    {:http_error, 401, %{"error" => %{"message" => "invalid api key"}}}}
  end

  test "stream_chat/4 errors without hitting the network when the API key is missing" do
    assert {:error, :missing_api_key} =
             Gemini.stream_chat(
               [%{role: "user", parts: [%{text: "hi"}]}],
               [],
               [api_key: nil],
               self()
             )
  end

  test "stream_chat/4 reports a decode error instead of crashing on a malformed SSE event" do
    body = "data: {not valid json\n\n"

    Req.Test.stub(Gemini, fn conn -> Plug.Conn.send_resp(conn, 200, body) end)

    assert {:ok, ref, _task_pid} =
             Gemini.stream_chat([%{role: "user", parts: [%{text: "hi"}]}], [], [], self())

    assert_receive {:llm_stream_error, ^ref, {:decode_error, _reason}}
    refute_received {:llm_stream_end, ^ref, _response}
  end

  test "stream_chat/4 surfaces a mid-stream error event as a provider error" do
    body =
      sse([
        %{candidates: [%{content: %{role: "model", parts: [%{text: "Half"}]}}]},
        %{error: %{code: 503, message: "The model is overloaded.", status: "UNAVAILABLE"}}
      ])

    Req.Test.stub(Gemini, fn conn -> Plug.Conn.send_resp(conn, 200, body) end)

    assert {:ok, ref, _task_pid} =
             Gemini.stream_chat([%{role: "user", parts: [%{text: "hi"}]}], [], [], self())

    assert_receive {:llm_stream_error, ^ref,
                    {:provider_error, %{"error" => %{"message" => "The model is overloaded."}}}}

    refute_received {:llm_stream_end, ^ref, _response}
  end

  test "config_spec/0 and capabilities/0 describe the backend" do
    assert [%{key: :api_key, type: :secret} | _] = Gemini.config_spec()
    assert :chat in Gemini.capabilities()
    assert :embeddings in Gemini.capabilities()
  end

  test "test_connection/1 succeeds when the configured credentials work" do
    Req.Test.stub(Gemini, fn conn ->
      Req.Test.json(conn, %{
        "candidates" => [
          %{"content" => %{"parts" => [%{"text" => "pong"}]}, "finishReason" => "STOP"}
        ],
        "usageMetadata" => %{"promptTokenCount" => 1, "candidatesTokenCount" => 1}
      })
    end)

    assert {:ok, _info} = Gemini.test_connection()
  end

  test "test_connection/1 surfaces an error when the credentials don't work" do
    Req.Test.stub(Gemini, fn conn ->
      conn |> Plug.Conn.put_status(401) |> Req.Test.json(%{"error" => %{"message" => "bad key"}})
    end)

    assert {:error, {:http_error, 401, _body}} = Gemini.test_connection()
  end

  test "chat/2 reports an unexpected response, not a refusal, for a 200 body without candidates" do
    Req.Test.stub(Gemini, fn conn -> Req.Test.json(conn, %{"modelVersion" => "x"}) end)

    assert {:error, {:unexpected_response, _body}} =
             Gemini.chat([%{role: "user", parts: [%{text: "hi"}]}])
  end

  test "chat/2 counts thinking tokens as output" do
    Req.Test.stub(Gemini, fn conn ->
      Req.Test.json(conn, %{
        "candidates" => [
          %{"content" => %{"parts" => [%{"text" => "ok"}]}, "finishReason" => "STOP"}
        ],
        "usageMetadata" => %{
          "promptTokenCount" => 5,
          "candidatesTokenCount" => 3,
          "thoughtsTokenCount" => 40
        }
      })
    end)

    assert {:ok, %{output_tokens: 43}} = Gemini.chat([%{role: "user", parts: [%{text: "hi"}]}])
  end

  test "stream_chat/4 maps a blocked prompt to :refusal" do
    body = sse([%{promptFeedback: %{blockReason: "SAFETY"}}])
    Req.Test.stub(Gemini, fn conn -> Plug.Conn.send_resp(conn, 200, body) end)

    assert {:ok, ref, _task_pid} =
             Gemini.stream_chat([%{role: "user", parts: [%{text: "hi"}]}], [], [], self())

    assert_receive {:llm_stream_end, ^ref, %{stop_reason: :refusal}}
  end

  # Gemini 3 400s on a replayed functionCall missing its thoughtSignature.
  test "encode_messages/1 replays a function call's thought signature" do
    history = [
      %{
        role: :assistant,
        content: nil,
        content_blocks: [
          %{
            "type" => "tool_use",
            "id" => "call_1",
            "name" => "get_financials",
            "input" => %{"ticker" => "NVDA"},
            "thought_signature" => "sig-1"
          }
        ]
      }
    ]

    assert [%{role: "model", parts: [part]}] = Gemini.encode_messages(history)

    assert part == %{
             functionCall: %{name: "get_financials", args: %{"ticker" => "NVDA"}},
             thoughtSignature: "sig-1"
           }
  end

  test "encode_messages/1 and encode_tools/1 produce Gemini's parts/functionDeclarations shapes" do
    history = [
      %{role: :user, content: "hi", content_blocks: []},
      %{
        role: :assistant,
        content: nil,
        content_blocks: [
          %{"type" => "thinking", "thinking" => "x", "signature" => "s"},
          %{"type" => "tool_use", "id" => nil, "name" => "list_companies", "input" => nil}
        ]
      },
      %{
        role: :tool,
        content: nil,
        content_blocks: [
          %{"type" => "tool_result", "name" => "list_companies", "content" => ~s({"a":1})}
        ]
      }
    ]

    assert Gemini.encode_messages(history) == [
             %{role: "user", parts: [%{text: "hi"}]},
             %{role: "model", parts: [%{functionCall: %{name: "list_companies", args: %{}}}]},
             %{
               role: "user",
               parts: [%{functionResponse: %{name: "list_companies", response: %{"a" => 1}}}]
             }
           ]

    tools = [
      %{name: "none", description: "d", parameters: %{"type" => "object", "properties" => %{}}},
      %{
        name: "some",
        description: "d",
        parameters: %{
          "type" => "object",
          "properties" => %{"q" => %{"type" => "string"}},
          "required" => []
        }
      }
    ]

    assert Gemini.encode_tools(tools) == [
             %{
               functionDeclarations: [
                 %{name: "none", description: "d"},
                 %{
                   name: "some",
                   description: "d",
                   parameters: %{
                     "type" => "object",
                     "properties" => %{"q" => %{"type" => "string"}}
                   }
                 }
               ]
             }
           ]
  end
end
