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

  test "chat/2 returns unexpected_response for an unrecognized 200 body" do
    Req.Test.stub(Ollama, fn conn ->
      Req.Test.json(conn, %{"unexpected" => true})
    end)

    assert {:error, {:unexpected_response, %{"unexpected" => true}}} =
             Ollama.chat([%{role: "user", content: "hi"}])
  end

  test "chat/2 returns missing_config when no chat model is configured" do
    assert {:error, :missing_config} =
             Ollama.chat([%{role: "user", content: "hi"}], model: nil)
  end

  test "available?/1 returns ok with model names when Ollama is reachable" do
    Req.Test.stub(Ollama, fn conn ->
      assert conn.request_path == "/api/tags"

      Req.Test.json(conn, %{
        "models" => [%{"name" => "qwen3:latest"}, %{"name" => "nomic-embed-text:latest"}]
      })
    end)

    assert {:ok, ["qwen3:latest", "nomic-embed-text:latest"]} = Ollama.available?()
  end

  test "available?/1 surfaces a non-200 response as an error" do
    Req.Test.stub(Ollama, fn conn ->
      conn |> Plug.Conn.put_status(500) |> Req.Test.json(%{"error" => "boom"})
    end)

    assert {:error, {:http_error, 500, %{"error" => "boom"}}} = Ollama.available?()
  end

  test "available?/1 surfaces a transport error (e.g. Ollama not running)" do
    Req.Test.stub(Ollama, fn conn -> Req.Test.transport_error(conn, :econnrefused) end)

    assert {:error, %Req.TransportError{reason: :econnrefused}} = Ollama.available?()
  end

  test "embed/2 returns one vector per input" do
    Req.Test.stub(Ollama, fn conn ->
      assert conn.request_path == "/api/embed"
      Req.Test.json(conn, %{"embeddings" => [[0.1, 0.2], [0.3, 0.4]]})
    end)

    assert {:ok, [[0.1, 0.2], [0.3, 0.4]]} = Ollama.embed(["chunk one", "chunk two"])
  end

  test "config_spec/0 and capabilities/0 describe the backend" do
    assert [%{key: :base_url, type: :string} | _] = Ollama.config_spec()
    assert Enum.sort(Ollama.capabilities()) == [:chat, :embeddings, :streaming, :tools]
  end

  test "test_connection/1 lists models when the server is reachable" do
    Req.Test.stub(Ollama, fn conn ->
      assert conn.request_path == "/api/tags"
      Req.Test.json(conn, %{"models" => [%{"name" => "qwen3"}]})
    end)

    assert {:ok, %{models: ["qwen3"]}} = Ollama.test_connection()
  end

  test "test_connection/1 surfaces an error when the server is unreachable" do
    Req.Test.stub(Ollama, fn conn ->
      conn |> Plug.Conn.put_status(500) |> Req.Test.json(%{"error" => "unreachable"})
    end)

    assert {:error, {:http_error, 500, %{"error" => "unreachable"}}} = Ollama.test_connection()
  end

  test "stream_chat/4 streams text deltas then a final normalized response" do
    ndjson =
      Enum.join(
        [
          Jason.encode!(%{message: %{role: "assistant", content: "Hello"}, done: false}),
          Jason.encode!(%{message: %{role: "assistant", content: " world"}, done: false}),
          Jason.encode!(%{
            message: %{role: "assistant", content: ""},
            done: true,
            done_reason: "stop",
            prompt_eval_count: 10,
            eval_count: 5
          })
        ],
        "\n"
      )

    Req.Test.stub(Ollama, fn conn ->
      assert conn.request_path == "/api/chat"
      Plug.Conn.send_resp(conn, 200, ndjson)
    end)

    assert {:ok, ref, _task_pid} =
             Ollama.stream_chat([%{role: "user", content: "hi"}], [], [], self())

    assert_receive {:llm_stream_delta, ^ref, "Hello"}
    assert_receive {:llm_stream_delta, ^ref, " world"}

    assert_receive {:llm_stream_end, ^ref, response}
    assert response.content == "Hello world"
    assert response.tool_calls == []
    assert response.stop_reason == :end_turn
    assert response.input_tokens == 10
    assert response.output_tokens == 5
  end

  test "stream_chat/4 accumulates a streamed tool call" do
    ndjson =
      Enum.join(
        [
          Jason.encode!(%{
            message: %{
              role: "assistant",
              content: "",
              tool_calls: [
                %{function: %{name: "get_financials", arguments: %{ticker: "NVDA"}}}
              ]
            },
            done: false
          }),
          Jason.encode!(%{
            message: %{role: "assistant", content: ""},
            done: true,
            done_reason: "stop"
          })
        ],
        "\n"
      )

    Req.Test.stub(Ollama, fn conn -> Plug.Conn.send_resp(conn, 200, ndjson) end)

    assert {:ok, ref, _task_pid} =
             Ollama.stream_chat([%{role: "user", content: "hi"}], [], [], self())

    assert_receive {:llm_stream_end, ^ref, response}
    assert response.stop_reason == :tool_use

    assert [%{name: "get_financials", input: %{"ticker" => "NVDA"}, id: nil}] =
             response.tool_calls

    refute_received {:llm_stream_delta, ^ref, _text}
  end

  test "stream_chat/4 surfaces non-200 responses as an error" do
    Req.Test.stub(Ollama, fn conn ->
      conn |> Plug.Conn.put_status(500) |> Req.Test.json(%{"error" => "model not found"})
    end)

    assert {:ok, ref, _task_pid} =
             Ollama.stream_chat([%{role: "user", content: "hi"}], [], [], self())

    assert_receive {:llm_stream_error, ^ref, {:http_error, 500, %{"error" => "model not found"}}}
  end

  test "stream_chat/4 skips a malformed NDJSON line instead of crashing the stream" do
    ndjson =
      Enum.join(
        [
          "{not valid json",
          Jason.encode!(%{
            message: %{role: "assistant", content: "still works"},
            done: true,
            done_reason: "stop"
          })
        ],
        "\n"
      )

    Req.Test.stub(Ollama, fn conn -> Plug.Conn.send_resp(conn, 200, ndjson) end)

    assert {:ok, ref, _task_pid} =
             Ollama.stream_chat([%{role: "user", content: "hi"}], [], [], self())

    assert_receive {:llm_stream_end, ^ref, response}
    assert response.content == "still works"
  end

  defp stream_lines(lines) do
    Req.Test.stub(Ollama, fn conn ->
      Plug.Conn.send_resp(conn, 200, Enum.map_join(lines, "\n", &Jason.encode!/1))
    end)

    assert {:ok, ref, _task_pid} =
             Ollama.stream_chat([%{role: "user", content: "hi"}], [], [], self())

    receive do
      {:llm_stream_end, ^ref, response} -> {:ok, response}
      {:llm_stream_error, ^ref, reason} -> {:error, reason}
    after
      1000 -> flunk("no stream result")
    end
  end

  test "stream_chat/4 reports :error when the stream ends without a done line" do
    assert {:ok, response} =
             stream_lines([%{message: %{role: "assistant", content: "Half"}, done: false}])

    assert response.content == "Half"
    assert response.stop_reason == :error
  end

  test "stream_chat/4 treats a done line without done_reason as a clean stop" do
    assert {:ok, %{stop_reason: :end_turn}} =
             stream_lines([%{message: %{role: "assistant", content: "Hi"}, done: true}])
  end

  test "stream_chat/4 surfaces an error line as a stream error" do
    assert {:error, {:provider_error, %{"error" => "model runner crashed"}}} =
             stream_lines([
               %{message: %{role: "assistant", content: "Hi"}, done: false},
               %{error: "model runner crashed"}
             ])
  end

  test "encode_messages/1 sends tool calls as native objects and ignores non-tool blocks" do
    history = [
      %{
        role: :assistant,
        content: nil,
        content_blocks: [
          %{"type" => "thinking", "thinking" => "x", "signature" => "s"},
          %{"type" => "tool_use", "id" => nil, "name" => "get_financials", "input" => %{"a" => 1}}
        ]
      },
      %{role: :assistant, content: "plain", content_blocks: [%{"type" => "thinking"}]},
      %{
        role: :tool,
        content: nil,
        content_blocks: [%{"type" => "tool_result", "content" => "{}"}]
      }
    ]

    assert Ollama.encode_messages(history) == [
             %{
               role: "assistant",
               content: "",
               tool_calls: [%{function: %{name: "get_financials", arguments: %{"a" => 1}}}]
             },
             %{role: "assistant", content: "plain"},
             %{role: "tool", content: "{}"}
           ]
  end
end
