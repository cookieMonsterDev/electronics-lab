defmodule Equuleus.Chat.AgentTest do
  # SQLite's Sandbox mode doesn't isolate concurrent transactions the way
  # Postgres does (see Equuleus.DataCase's moduledoc), so this runs serialized.
  use Equuleus.DataCase, async: false

  alias Equuleus.Chat
  alias Equuleus.Chat.Agent
  alias Equuleus.Companies
  alias Equuleus.Financials

  setup do
    Chat.cancel_all_agent_runs()
    on_exit(&Chat.cancel_all_agent_runs/0)
    :ok
  end

  defp ndjson(lines), do: Enum.map_join(lines, "\n", &Jason.encode!/1)

  test "run/2 streams and persists a single text-only turn" do
    {:ok, conversation} = Chat.create_conversation(%{backend: "ollama", model: "qwen3"})
    {:ok, _user} = Chat.create_message(conversation.id, %{role: :user, content: "hi"})

    body =
      ndjson([
        %{message: %{role: "assistant", content: "Hello"}, done: false},
        %{message: %{role: "assistant", content: " there"}, done: false},
        %{
          message: %{role: "assistant", content: ""},
          done: true,
          done_reason: "stop",
          prompt_eval_count: 3,
          eval_count: 2
        }
      ])

    Req.Test.stub(Equuleus.LLM.Backend.Ollama, fn conn -> Plug.Conn.send_resp(conn, 200, body) end)

    assert {:ok, ref, _task_pid} = Agent.run(conversation, self())

    assert_receive {:agent_turn_delta, ^ref, 0, "Hello"}
    assert_receive {:agent_turn_delta, ^ref, 0, " there"}
    assert_receive {:agent_turn_result, ^ref, 0, message, []}
    assert_receive {:agent_done, ^ref}
    refute_received {:agent_error, ^ref, _reason}

    assert message.role == :assistant
    assert message.content == "Hello there"
    assert message.input_tokens == 3
    assert message.output_tokens == 2

    assert [user_message, assistant_message] = Chat.list_messages(conversation.id)
    assert user_message.role == :user
    assert assistant_message.id == message.id

    assert Chat.get_conversation(conversation.id).updated_at != nil
  end

  test "run/2 formats Gemini user messages as parts, not content" do
    {:ok, conversation} =
      Chat.create_conversation(%{backend: "gemini", model: "gemini-3.5-flash"})

    {:ok, _user} = Chat.create_message(conversation.id, %{role: :user, content: "Hi?"})

    response_body =
      Enum.map_join(
        [
          %{candidates: [%{content: %{role: "model", parts: [%{text: "Hello"}]}}]},
          %{
            candidates: [%{content: %{parts: [%{text: "!"}]}, finishReason: "STOP"}],
            usageMetadata: %{promptTokenCount: 2, candidatesTokenCount: 2}
          }
        ],
        "",
        fn event -> "data: #{Jason.encode!(event)}\n\n" end
      )

    Req.Test.stub(Equuleus.LLM.Backend.Gemini, fn conn ->
      {:ok, raw_body, conn} = Plug.Conn.read_body(conn)
      request_body = Jason.decode!(raw_body)

      assert [%{"role" => "user", "parts" => [%{"text" => "Hi?"}]}] = request_body["contents"]
      refute Enum.any?(request_body["contents"], &Map.has_key?(&1, "content"))

      [tool] = request_body["tools"]
      declarations = tool["functionDeclarations"]
      assert Enum.any?(declarations, &(&1["name"] == "list_companies"))

      # Gemini 400s on OBJECT schemas with empty properties — paramless
      # tools must omit `parameters` entirely.
      list_companies = Enum.find(declarations, &(&1["name"] == "list_companies"))
      refute Map.has_key?(list_companies, "parameters")

      for declaration <- declarations do
        properties = get_in(declaration, ["parameters", "properties"])
        refute properties == %{}
      end

      Plug.Conn.send_resp(conn, 200, response_body)
    end)

    assert {:ok, ref, _task_pid} = Agent.run(conversation, self())
    assert_receive {:agent_turn_result, ^ref, 0, message, []}
    assert_receive {:agent_done, ^ref}
    assert message.content == "Hello!"
  end

  test "run/2 executes a tool call turn, then streams the final answer" do
    {:ok, company} =
      Companies.create_company(%{cik: "1045810", name: "NVIDIA Corp", ticker: "NVDA"})

    Financials.sync_facts(company.id, %{
      "facts" => %{
        "us-gaap" => %{
          "Revenues" => %{
            "units" => %{
              "USD" => [
                %{
                  "end" => "2026-01-25",
                  "val" => 130_497_000_000,
                  "accn" => "acc1",
                  "fy" => 2026,
                  "fp" => "FY",
                  "form" => "10-K",
                  "filed" => "2026-02-25"
                }
              ]
            }
          }
        }
      }
    })

    {:ok, conversation} = Chat.create_conversation(%{backend: "ollama", model: "qwen3"})
    {:ok, _user} = Chat.create_message(conversation.id, %{role: :user, content: "NVDA revenue?"})

    tool_call_turn =
      ndjson([
        %{
          message: %{
            role: "assistant",
            content: "",
            tool_calls: [
              %{function: %{name: "get_financials", arguments: %{ticker: "NVDA"}}}
            ]
          },
          done: false
        },
        %{message: %{role: "assistant", content: ""}, done: true, done_reason: "stop"}
      ])

    final_turn =
      ndjson([
        %{
          message: %{role: "assistant", content: "NVDA's FY2026 revenue was $130.5B."},
          done: false
        },
        %{message: %{role: "assistant", content: ""}, done: true, done_reason: "stop"}
      ])

    counter = start_supervised!({Elixir.Agent, fn -> 0 end})

    Req.Test.stub(Equuleus.LLM.Backend.Ollama, fn conn ->
      turn = Elixir.Agent.get_and_update(counter, &{&1, &1 + 1})
      body = if turn == 0, do: tool_call_turn, else: final_turn
      Plug.Conn.send_resp(conn, 200, body)
    end)

    assert {:ok, ref, _task_pid} = Agent.run(conversation, self())

    assert_receive {:agent_turn_result, ^ref, 0, tool_turn_message, tool_calls}, 1000
    assert [%{name: "get_financials", input: %{"ticker" => "NVDA"}, id: call_id}] = tool_calls
    assert call_id =~ ~r/^call_[0-9a-f]{16}$/

    assert [%{"type" => "tool_use", "name" => "get_financials"}] =
             tool_turn_message.content_blocks

    assert_receive {:agent_turn_delta, ^ref, 1, "NVDA's FY2026 revenue was $130.5B."}
    assert_receive {:agent_turn_result, ^ref, 1, final_message, []}
    assert_receive {:agent_done, ^ref}

    assert final_message.content == "NVDA's FY2026 revenue was $130.5B."

    messages = Chat.list_messages(conversation.id)
    assert length(messages) == 4

    assert [user, assistant_tool_call, tool_result, assistant_final] = messages
    assert user.role == :user
    assert assistant_tool_call.role == :assistant
    assert tool_result.role == :tool
    assert assistant_final.role == :assistant

    assert [%{"tool_use_id" => ^call_id, "name" => "get_financials", "content" => content}] =
             tool_result.content_blocks

    assert [%{"id" => ^call_id}] = assistant_tool_call.content_blocks

    assert Jason.decode!(content)["facts"] != []
  end

  test "run/2 reports an error when the backend fails" do
    {:ok, conversation} = Chat.create_conversation(%{backend: "ollama", model: "qwen3"})
    {:ok, _user} = Chat.create_message(conversation.id, %{role: :user, content: "hi"})

    Req.Test.stub(Equuleus.LLM.Backend.Ollama, fn conn ->
      conn |> Plug.Conn.put_status(500) |> Req.Test.json(%{"error" => "boom"})
    end)

    assert {:ok, ref, _task_pid} = Agent.run(conversation, self())

    assert_receive {:agent_error, ^ref, {:http_error, 500, %{"error" => "boom"}}}
  end

  test "run/2 reports {:agent_error, ref, :unknown_backend} instead of crashing on a stale backend name" do
    {:ok, conversation} = Chat.create_conversation(%{backend: "ollama", model: "qwen3"})
    {:ok, _user} = Chat.create_message(conversation.id, %{role: :user, content: "hi"})

    # Simulate a conversation whose backend was valid when created but has
    # since been removed from the registry (bypassing the changeset's
    # `validate_inclusion`, which a normal `Chat.update_conversation/2` call
    # never would) — `Equuleus.LLM.backend_module/1` reports this as
    # `{:error, :unknown_backend}` and the loop must forward it, not crash
    # on `backend_tool_defs/1`'s missing function clause.
    conversation = %{conversation | backend: "made-up"}

    assert {:ok, ref, _task_pid} = Agent.run(conversation, self())

    assert_receive {:agent_error, ^ref, :unknown_backend}
  end

  test "run/2 tolerates a tool message with no content blocks instead of crashing" do
    {:ok, conversation} = Chat.create_conversation(%{backend: "ollama", model: "qwen3"})
    {:ok, _user} = Chat.create_message(conversation.id, %{role: :user, content: "hi"})

    # A `:tool` message is only ever persisted with exactly one content
    # block (see `Agent.run_tools/2`), but this builds one with none to
    # exercise the defensive fallback in `to_backend_message/2` instead of
    # a `[block] = message.content_blocks` crash.
    {:ok, _tool_message} =
      Chat.create_message(conversation.id, %{role: :tool, content_blocks: []})

    body =
      ndjson([
        %{
          message: %{role: "assistant", content: "ok"},
          done: true,
          done_reason: "stop"
        }
      ])

    Req.Test.stub(Equuleus.LLM.Backend.Ollama, fn conn -> Plug.Conn.send_resp(conn, 200, body) end)

    assert {:ok, ref, _task_pid} = Agent.run(conversation, self())

    assert_receive {:agent_turn_result, ^ref, 0, message, []}
    assert_receive {:agent_done, ^ref}
    assert message.content == "ok"
  end

  test "run/2 cancels the hung backend task and reports a timeout instead of hanging forever" do
    Application.put_env(:equuleus, Agent, stream_timeout: 50)
    on_exit(fn -> Application.delete_env(:equuleus, Agent) end)

    {:ok, conversation} = Chat.create_conversation(%{backend: "ollama", model: "qwen3"})
    {:ok, _user} = Chat.create_message(conversation.id, %{role: :user, content: "hi"})

    test_pid = self()

    Req.Test.stub(Equuleus.LLM.Backend.Ollama, fn conn ->
      # This plug body runs inside the backend's own supervised streaming
      # task — reporting its pid lets the test verify that pid actually
      # gets killed once the loop's stream_timeout elapses, instead of
      # merely that a timeout error was reported.
      send(test_pid, {:stream_task_pid, self()})
      Process.sleep(:infinity)
      conn
    end)

    assert {:ok, ref, _task_pid} = Agent.run(conversation, self())

    assert_receive {:stream_task_pid, task_pid}, 1000
    task_monitor = Process.monitor(task_pid)

    assert_receive {:agent_error, ^ref, :timeout}, 1000
    assert_receive {:DOWN, ^task_monitor, :process, ^task_pid, _reason}, 1000
  end

  test "run/2 returns task_pid and terminating it cancels the backend stream task" do
    {:ok, conversation} = Chat.create_conversation(%{backend: "ollama", model: "qwen3"})
    {:ok, _user} = Chat.create_message(conversation.id, %{role: :user, content: "hi"})

    test_pid = self()

    Req.Test.stub(Equuleus.LLM.Backend.Ollama, fn conn ->
      send(test_pid, {:stream_task_pid, self()})
      Process.sleep(:infinity)
      conn
    end)

    assert {:ok, ref, agent_pid} = Agent.run(conversation, self())
    assert is_pid(agent_pid)

    assert_receive {:stream_task_pid, stream_pid}, 1000
    agent_monitor = Process.monitor(agent_pid)
    stream_monitor = Process.monitor(stream_pid)

    assert :ok = Task.Supervisor.terminate_child(Equuleus.TaskSupervisor, agent_pid)

    assert_receive {:DOWN, ^agent_monitor, :process, ^agent_pid, _reason}, 1000
    assert_receive {:DOWN, ^stream_monitor, :process, ^stream_pid, _reason}, 1000
    refute_receive {:agent_done, ^ref}
    refute_receive {:agent_error, ^ref, _reason}
  end

  test "trim_to_context_budget drops a tool_use turn with its tool results, never orphaning tool_result" do
    {:ok, conversation} = Chat.create_conversation(%{backend: "ollama", model: "qwen3"})

    {:ok, _old_user} =
      Chat.create_message(conversation.id, %{
        role: :user,
        content: "old question",
        input_tokens: 1,
        output_tokens: 0
      })

    {:ok, _old_tool_use} =
      Chat.create_message(conversation.id, %{
        role: :assistant,
        content: "",
        content_blocks: [
          %{
            "type" => "tool_use",
            "id" => "call_old",
            "name" => "list_companies",
            "input" => %{}
          }
        ],
        input_tokens: 60_000,
        output_tokens: 10
      })

    # ~110k tokens at chars/4: keeping this unit would exceed the 100k
    # budget once the recent turn is already kept.
    {:ok, _old_tool_result} =
      Chat.create_message(conversation.id, %{
        role: :tool,
        content_blocks: [
          %{
            "type" => "tool_result",
            "tool_use_id" => "call_old",
            "name" => "list_companies",
            "content" => Jason.encode!(%{companies: String.duplicate("x", 440_000)})
          }
        ],
        input_tokens: 50_000,
        output_tokens: 0
      })

    {:ok, _recent_user} =
      Chat.create_message(conversation.id, %{
        role: :user,
        content: "recent question",
        input_tokens: 10,
        output_tokens: 0
      })

    body =
      ndjson([
        %{
          message: %{role: "assistant", content: "ok"},
          done: true,
          done_reason: "stop"
        }
      ])

    test_pid = self()

    Req.Test.stub(Equuleus.LLM.Backend.Ollama, fn conn ->
      {:ok, raw_body, conn} = Plug.Conn.read_body(conn)
      request_body = Jason.decode!(raw_body)
      send(test_pid, {:captured_messages, request_body["messages"]})
      Plug.Conn.send_resp(conn, 200, body)
    end)

    assert {:ok, ref, _task_pid} = Agent.run(conversation, self())
    assert_receive {:agent_done, ^ref}
    assert_receive {:captured_messages, messages}

    # Old tool pair must be dropped entirely; recent user message kept.
    roles = Enum.map(messages, & &1["role"])
    assert "tool" not in roles

    refute Enum.any?(messages, fn msg ->
             get_in(msg, ["tool_calls"]) != nil or
               (is_list(msg["content"]) and
                  Enum.any?(List.wrap(msg["content"]), &(&1["type"] == "tool_result")))
           end)

    assert List.last(messages)["role"] == "user"
    assert List.last(messages)["content"] == "recent question"
  end

  describe "stop-reason handling" do
    test "run/2 reports :agent_stopped with :max_tokens instead of :agent_done when Ollama's done_reason is length" do
      {:ok, conversation} = Chat.create_conversation(%{backend: "ollama", model: "qwen3"})
      {:ok, _user} = Chat.create_message(conversation.id, %{role: :user, content: "hi"})

      body =
        ndjson([
          %{
            message: %{role: "assistant", content: "this got cut off"},
            done: true,
            done_reason: "length"
          }
        ])

      Req.Test.stub(Equuleus.LLM.Backend.Ollama, fn conn ->
        Plug.Conn.send_resp(conn, 200, body)
      end)

      assert {:ok, ref, _task_pid} = Agent.run(conversation, self())

      assert_receive {:agent_turn_result, ^ref, 0, message, []}
      assert_receive {:agent_stopped, ^ref, :max_tokens}
      refute_received {:agent_done, ^ref}
      assert message.content == "this got cut off"

      # The truncated turn is still persisted, unlike a genuine error.
      assert [_user, assistant] = Chat.list_messages(conversation.id)
      assert assistant.content == "this got cut off"
    end

    test "run/2 reports :agent_stopped with :refusal instead of :agent_done on an Anthropic refusal" do
      {:ok, conversation} =
        Chat.create_conversation(%{backend: "anthropic", model: "claude-opus-4-8"})

      {:ok, _user} = Chat.create_message(conversation.id, %{role: :user, content: "hi"})

      body =
        sse([
          {"message_start", %{type: "message_start", message: %{usage: %{input_tokens: 1}}}},
          {"message_delta",
           %{type: "message_delta", delta: %{stop_reason: "refusal"}, usage: %{output_tokens: 1}}},
          {"message_stop", %{type: "message_stop"}}
        ])

      Req.Test.stub(Equuleus.LLM.Backend.Anthropic, fn conn ->
        Plug.Conn.send_resp(conn, 200, body)
      end)

      assert {:ok, ref, _task_pid} = Agent.run(conversation, self())

      assert_receive {:agent_turn_result, ^ref, 0, _message, []}
      assert_receive {:agent_stopped, ^ref, :refusal}
      refute_received {:agent_done, ^ref}
    end

    test "run/2 reports :agent_stopped with :error on an unrecognized Anthropic stop_reason" do
      {:ok, conversation} =
        Chat.create_conversation(%{backend: "anthropic", model: "claude-opus-4-8"})

      {:ok, _user} = Chat.create_message(conversation.id, %{role: :user, content: "hi"})

      body =
        sse([
          {"message_start", %{type: "message_start", message: %{usage: %{input_tokens: 1}}}},
          {"message_delta",
           %{
             type: "message_delta",
             delta: %{stop_reason: "some_future_reason"},
             usage: %{output_tokens: 1}
           }},
          {"message_stop", %{type: "message_stop"}}
        ])

      Req.Test.stub(Equuleus.LLM.Backend.Anthropic, fn conn ->
        Plug.Conn.send_resp(conn, 200, body)
      end)

      assert {:ok, ref, _task_pid} = Agent.run(conversation, self())

      assert_receive {:agent_turn_result, ^ref, 0, _message, []}
      assert_receive {:agent_stopped, ^ref, :error}
      refute_received {:agent_done, ^ref}
    end
  end

  describe "system prompt precedence" do
    # The hardcoded fallback in `Equuleus.Chat.Agent`, copied verbatim so
    # these tests notice if it ever drifts from what's actually compiled in.
    @hardcoded_fallback """
    You are Equuleus, a financial research assistant grounded in the user's
    local knowledge base of tracked companies' SEC filings and financial
    facts. Prefer tool data over your own memory: call get_financials for
    exact numbers and search_knowledge_base for qualitative filing text, and
    say plainly when data is missing or stale rather than guessing. Cite
    search_knowledge_base results with [source:N] markers. You provide
    analysis and information, not investment advice or a recommendation to
    buy or sell — say so if asked to make one.
    """

    defp sse(events) do
      Enum.map_join(events, "", fn {event, data} ->
        "event: #{event}\ndata: #{Jason.encode!(data)}\n\n"
      end)
    end

    defp stub_anthropic_and_capture_system(test_pid) do
      body =
        sse([
          {"message_start", %{type: "message_start", message: %{usage: %{input_tokens: 1}}}},
          {"message_delta",
           %{
             type: "message_delta",
             delta: %{stop_reason: "end_turn"},
             usage: %{output_tokens: 1}
           }},
          {"message_stop", %{type: "message_stop"}}
        ])

      Req.Test.stub(Equuleus.LLM.Backend.Anthropic, fn conn ->
        {:ok, raw_body, conn} = Plug.Conn.read_body(conn)
        request_body = Jason.decode!(raw_body)
        [%{"text" => system_text}] = request_body["system"]
        send(test_pid, {:captured_system_prompt, system_text})
        Plug.Conn.send_resp(conn, 200, body)
      end)
    end

    test "a conversation's system_prompt_override wins over everything else" do
      {:ok, conversation} =
        Chat.create_conversation(%{
          backend: "anthropic",
          model: "claude-opus-4-8",
          system_prompt_override: "You are a pirate-themed assistant."
        })

      {:ok, _user} = Chat.create_message(conversation.id, %{role: :user, content: "hi"})

      stub_anthropic_and_capture_system(self())

      assert {:ok, ref, _task_pid} = Agent.run(conversation, self())
      assert_receive {:agent_done, ^ref}
      assert_receive {:captured_system_prompt, "You are a pirate-themed assistant."}
    end

    test "with no override, the default prompt preset's content is used" do
      # The seed migration inserts "Financial research" as the default, so
      # promoting a distinct new preset proves this reads the *preset
      # table*, not just coincidentally matching the hardcoded fallback
      # (whose text happens to equal that seeded preset's content).
      {:ok, preset} =
        Chat.create_prompt_preset(%{name: "Casual", content: "You are a casual chat buddy."})

      assert {:ok, _preset} = Chat.set_default_prompt_preset(preset)

      {:ok, conversation} =
        Chat.create_conversation(%{backend: "anthropic", model: "claude-opus-4-8"})

      {:ok, _user} = Chat.create_message(conversation.id, %{role: :user, content: "hi"})

      stub_anthropic_and_capture_system(self())

      assert {:ok, ref, _task_pid} = Agent.run(conversation, self())
      assert_receive {:agent_done, ^ref}
      assert_receive {:captured_system_prompt, "You are a casual chat buddy."}
    end

    test "with no override and no default preset, the hardcoded fallback is used" do
      Enum.each(Chat.list_prompt_presets(), &Chat.delete_prompt_preset/1)
      assert Chat.default_prompt_preset() == nil

      {:ok, conversation} =
        Chat.create_conversation(%{backend: "anthropic", model: "claude-opus-4-8"})

      {:ok, _user} = Chat.create_message(conversation.id, %{role: :user, content: "hi"})

      stub_anthropic_and_capture_system(self())

      assert {:ok, ref, _task_pid} = Agent.run(conversation, self())
      assert_receive {:agent_done, ^ref}
      assert_receive {:captured_system_prompt, @hardcoded_fallback}
    end
  end

  defp ollama_tool_call_turn(name, arguments) do
    ndjson([
      %{
        message: %{
          role: "assistant",
          content: "",
          tool_calls: [%{function: %{name: name, arguments: arguments}}]
        },
        done: false
      },
      %{message: %{role: "assistant", content: ""}, done: true, done_reason: "stop"}
    ])
  end

  defp ollama_final_turn(text) do
    ndjson([%{message: %{role: "assistant", content: text}, done: true, done_reason: "stop"}])
  end

  # Serves `turns` in order on /api/chat (forwarding each request's
  # messages to the test) and a fixed vector on /api/embed.
  defp stub_ollama_turns(turns, embed_fun \\ &default_embed/1) do
    test_pid = self()
    counter = start_supervised!({Elixir.Agent, fn -> 0 end})

    Req.Test.stub(Equuleus.LLM.Backend.Ollama, fn conn ->
      case conn.request_path do
        "/api/embed" ->
          embed_fun.(conn)

        "/api/chat" ->
          {:ok, raw_body, conn} = Plug.Conn.read_body(conn)
          send(test_pid, {:captured_messages, Jason.decode!(raw_body)["messages"]})
          turn = Elixir.Agent.get_and_update(counter, &{&1, &1 + 1})
          Plug.Conn.send_resp(conn, 200, Enum.at(turns, turn, List.last(turns)))
      end
    end)
  end

  defp default_embed(conn),
    do: Req.Test.json(conn, %{"embeddings" => [List.duplicate(0.1, 768)]})

  defp tool_result_payload(conversation_id) do
    conversation_id
    |> Chat.list_messages()
    |> Enum.find(&(&1.role == :tool))
    |> Map.fetch!(:content_blocks)
    |> hd()
    |> Map.fetch!("content")
    |> Jason.decode!()
  end

  describe "tool failures" do
    test "invalid tool input persists an error tool_result and the loop continues" do
      {:ok, conversation} = Chat.create_conversation(%{backend: "ollama", model: "qwen3"})
      {:ok, _user} = Chat.create_message(conversation.id, %{role: :user, content: "revenue?"})

      stub_ollama_turns([
        ollama_tool_call_turn("get_financials", %{}),
        ollama_final_turn("Which company?")
      ])

      assert {:ok, ref, _task_pid} = Agent.run(conversation, self())
      assert_receive {:agent_done, ^ref}, 1000

      assert %{"error" => error} = tool_result_payload(conversation.id)
      assert error =~ "ticker"
    end

    @tag :capture_log
    test "a tool that raises still persists an error tool_result and the loop continues" do
      {:ok, conversation} = Chat.create_conversation(%{backend: "ollama", model: "qwen3"})
      {:ok, _user} = Chat.create_message(conversation.id, %{role: :user, content: "risks?"})

      stub_ollama_turns(
        [
          ollama_tool_call_turn("search_knowledge_base", %{query: "risks"}),
          ollama_final_turn("Search is unavailable.")
        ],
        fn _conn -> raise "embedder exploded" end
      )

      assert {:ok, ref, _task_pid} = Agent.run(conversation, self())
      assert_receive {:agent_done, ^ref}, 1000

      assert %{"error" => error} = tool_result_payload(conversation.id)
      assert error =~ "embedder exploded"
    end

    test "a tool_use persisted without its tool_result gets a synthesized error result" do
      {:ok, conversation} =
        Chat.create_conversation(%{backend: "anthropic", model: "claude-opus-4-8"})

      {:ok, _} = Chat.create_message(conversation.id, %{role: :user, content: "list them"})

      {:ok, _} =
        Chat.create_message(conversation.id, %{
          role: :assistant,
          content_blocks: [
            %{"type" => "tool_use", "id" => "toolu_1", "name" => "list_companies", "input" => %{}}
          ]
        })

      {:ok, _} = Chat.create_message(conversation.id, %{role: :user, content: "try again"})

      test_pid = self()

      Req.Test.stub(Equuleus.LLM.Backend.Anthropic, fn conn ->
        {:ok, raw_body, conn} = Plug.Conn.read_body(conn)
        send(test_pid, {:captured_messages, Jason.decode!(raw_body)["messages"]})
        Plug.Conn.send_resp(conn, 200, anthropic_end_turn())
      end)

      assert {:ok, ref, _task_pid} = Agent.run(conversation, self())
      assert_receive {:agent_done, ^ref}
      assert_receive {:captured_messages, messages}

      assert [
               %{"role" => "user", "content" => "list them"},
               %{
                 "role" => "assistant",
                 "content" => [%{"type" => "tool_use", "id" => "toolu_1"}]
               },
               %{
                 "role" => "user",
                 "content" => [%{"type" => "tool_result", "tool_use_id" => "toolu_1"} = result]
               },
               %{"role" => "user", "content" => "try again"}
             ] = messages

      assert %{"error" => _} = Jason.decode!(result["content"])
    end
  end

  describe "context budget" do
    test "an earlier turn's input_tokens (the whole prompt at the time) don't trigger trimming" do
      {:ok, conversation} = Chat.create_conversation(%{backend: "ollama", model: "qwen3"})

      for {role, content, input_tokens} <- [
            {:user, "q1", nil},
            {:assistant, "a1", 90_000},
            {:user, "q2", nil},
            {:assistant, "a2", 95_000},
            {:user, "q3", nil}
          ] do
        {:ok, _} =
          Chat.create_message(conversation.id, %{
            role: role,
            content: content,
            input_tokens: input_tokens,
            output_tokens: if(role == :assistant, do: 5)
          })
      end

      stub_ollama_turns([ollama_final_turn("ok")])

      assert {:ok, ref, _task_pid} = Agent.run(conversation, self())
      assert_receive {:agent_done, ^ref}
      assert_receive {:captured_messages, messages}

      assert Enum.map(messages, & &1["content"]) == ["q1", "a1", "q2", "a2", "q3"]
    end

    test "trimming never leaves a non-user message first" do
      {:ok, conversation} = Chat.create_conversation(%{backend: "ollama", model: "qwen3"})

      # ~75k + ~30k tokens at chars/4: q1 can't fit once q2..q3 are kept,
      # which would otherwise leave a1 as the first message sent.
      for {role, content} <- [
            {:user, String.duplicate("a", 300_000)},
            {:assistant, "a1"},
            {:user, String.duplicate("b", 120_000)},
            {:assistant, "a2"},
            {:user, "q3"}
          ] do
        {:ok, _} = Chat.create_message(conversation.id, %{role: role, content: content})
      end

      stub_ollama_turns([ollama_final_turn("ok")])

      assert {:ok, ref, _task_pid} = Agent.run(conversation, self())
      assert_receive {:agent_done, ^ref}
      assert_receive {:captured_messages, [first | _] = messages}

      assert first["role"] == "user"
      assert first["content"] == String.duplicate("b", 120_000)
      assert Enum.map(messages, & &1["role"]) == ["user", "assistant", "user"]
    end
  end

  test "Anthropic thinking blocks are persisted and replayed first, signature intact" do
    {:ok, conversation} =
      Chat.create_conversation(%{backend: "anthropic", model: "claude-opus-4-8"})

    {:ok, _user} = Chat.create_message(conversation.id, %{role: :user, content: "companies?"})

    tool_turn =
      sse([
        {"message_start", %{type: "message_start", message: %{usage: %{input_tokens: 10}}}},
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
           delta: %{type: "thinking_delta", thinking: "I should list them."}
         }},
        {"content_block_delta",
         %{
           type: "content_block_delta",
           index: 0,
           delta: %{type: "signature_delta", signature: "sig-abc"}
         }},
        {"content_block_start",
         %{
           type: "content_block_start",
           index: 1,
           content_block: %{type: "tool_use", id: "toolu_1", name: "list_companies"}
         }},
        {"content_block_delta",
         %{
           type: "content_block_delta",
           index: 1,
           delta: %{type: "input_json_delta", partial_json: "{}"}
         }},
        {"message_delta",
         %{type: "message_delta", delta: %{stop_reason: "tool_use"}, usage: %{output_tokens: 9}}}
      ])

    test_pid = self()
    counter = start_supervised!({Elixir.Agent, fn -> 0 end})

    Req.Test.stub(Equuleus.LLM.Backend.Anthropic, fn conn ->
      {:ok, raw_body, conn} = Plug.Conn.read_body(conn)
      send(test_pid, {:captured_messages, Jason.decode!(raw_body)["messages"]})
      turn = Elixir.Agent.get_and_update(counter, &{&1, &1 + 1})
      Plug.Conn.send_resp(conn, 200, if(turn == 0, do: tool_turn, else: anthropic_end_turn()))
    end)

    assert {:ok, ref, _task_pid} = Agent.run(conversation, self())
    assert_receive {:agent_turn_result, ^ref, 0, tool_turn_message, [%{name: "list_companies"}]}
    assert_receive {:agent_done, ^ref}

    thinking = %{
      "type" => "thinking",
      "thinking" => "I should list them.",
      "signature" => "sig-abc"
    }

    assert [^thinking, %{"type" => "tool_use", "id" => "toolu_1"}] =
             tool_turn_message.content_blocks

    assert_receive {:captured_messages, _first_request}
    assert_receive {:captured_messages, second_request}

    assert [
             _user,
             %{"role" => "assistant", "content" => [^thinking, %{"type" => "tool_use"}]},
             %{"role" => "user", "content" => [%{"type" => "tool_result"}]}
           ] = second_request
  end

  test "search sources are numbered after the conversation's existing citations" do
    {:ok, company} =
      Companies.create_company(%{cik: "1045810", name: "NVIDIA Corp", ticker: "NVDA"})

    stub_ollama_turns([
      ollama_tool_call_turn("search_knowledge_base", %{query: "GPUs"}),
      ollama_final_turn("NVIDIA designs GPUs [source:3].")
    ])

    {:ok, _} =
      Equuleus.RAG.ingest_filing(
        %{
          id: 1,
          company_id: company.id,
          form: "10-K",
          filing_date: ~D[2026-02-25],
          report_date: ~D[2026-01-25],
          primary_doc_url: "https://example.com/nvda.htm"
        },
        "<html><body><p>NVIDIA designs GPUs for gaming and AI.</p></body></html>"
      )

    {:ok, conversation} = Chat.create_conversation(%{backend: "ollama", model: "qwen3"})
    {:ok, _} = Chat.create_message(conversation.id, %{role: :user, content: "first"})

    {:ok, _} =
      Chat.create_message(conversation.id, %{
        role: :assistant,
        content_blocks: [
          %{"type" => "tool_use", "id" => nil, "name" => "search_materials", "input" => %{}}
        ]
      })

    {:ok, _} =
      Chat.create_message(conversation.id, %{
        role: :tool,
        content_blocks: [
          %{
            "type" => "tool_result",
            "tool_use_id" => nil,
            "name" => "search_materials",
            "content" =>
              Jason.encode!(%{
                sources: [%{source: 1, title: "Book"}, %{source: 2, title: "Article"}]
              })
          }
        ]
      })

    {:ok, _} = Chat.create_message(conversation.id, %{role: :assistant, content: "answer"})
    {:ok, _} = Chat.create_message(conversation.id, %{role: :user, content: "GPUs?"})

    assert {:ok, ref, _task_pid} = Agent.run(conversation, self())
    assert_receive {:agent_done, ^ref}, 1000

    citations = Chat.collect_citations(Chat.list_messages(conversation.id))
    assert Enum.sort(Map.keys(citations)) == [1, 2, 3]
    assert citations[1].title == "Book"
  end

  test "a later search in the same run numbers its sources after the earlier one's" do
    {:ok, company} =
      Companies.create_company(%{cik: "1045810", name: "NVIDIA Corp", ticker: "NVDA"})

    stub_ollama_turns([
      ollama_tool_call_turn("search_knowledge_base", %{query: "GPUs"}),
      ollama_tool_call_turn("search_knowledge_base", %{query: "GPUs"}),
      ollama_final_turn("NVIDIA designs GPUs [source:1] [source:2].")
    ])

    {:ok, _} =
      Equuleus.RAG.ingest_filing(
        %{
          id: 1,
          company_id: company.id,
          form: "10-K",
          filing_date: ~D[2026-02-25],
          report_date: ~D[2026-01-25],
          primary_doc_url: "https://example.com/nvda.htm"
        },
        "<html><body><p>NVIDIA designs GPUs for gaming and AI.</p></body></html>"
      )

    {:ok, conversation} = Chat.create_conversation(%{backend: "ollama", model: "qwen3"})
    {:ok, _} = Chat.create_message(conversation.id, %{role: :user, content: "GPUs?"})

    assert {:ok, ref, _task_pid} = Agent.run(conversation, self())
    assert_receive {:agent_done, ^ref}, 1000

    citations = Chat.collect_citations(Chat.list_messages(conversation.id))
    assert Enum.sort(Map.keys(citations)) == [1, 2]
  end

  describe "tool call ids" do
    # Regression: Ollama/Gemini tool calls were persisted with `"id" => nil`,
    # which OpenAI and Anthropic reject once the conversation switches to them.
    test "a history persisted from Ollama encodes with matching ids for OpenAI and Anthropic" do
      {:ok, conversation} = Chat.create_conversation(%{backend: "ollama", model: "qwen3"})
      {:ok, _} = Chat.create_message(conversation.id, %{role: :user, content: "companies?"})

      stub_ollama_turns([
        ollama_tool_call_turn("list_companies", %{}),
        ollama_final_turn("None yet.")
      ])

      assert {:ok, ref, _task_pid} = Agent.run(conversation, self())
      assert_receive {:agent_done, ^ref}, 1000

      history = Chat.list_messages(conversation.id)

      assert {:ok, openai} = Equuleus.LLM.encode_messages("openai", history)
      assert [%{tool_calls: [%{id: id}]}] = Enum.filter(openai, &Map.has_key?(&1, :tool_calls))
      assert is_binary(id)
      assert [%{tool_call_id: ^id}] = Enum.filter(openai, &(&1.role == "tool"))

      assert {:ok, anthropic} = Equuleus.LLM.encode_messages("anthropic", history)
      blocks = Enum.flat_map(anthropic, &List.wrap(&1.content))

      assert [%{type: "tool_use", id: ^id}] =
               Enum.filter(blocks, &match?(%{type: "tool_use"}, &1))

      assert [%{type: "tool_result", tool_use_id: ^id}] =
               Enum.filter(blocks, &match?(%{type: "tool_result"}, &1))
    end

    test "legacy nil-id tool calls are given ids when the history is rebuilt" do
      {:ok, conversation} =
        Chat.create_conversation(%{backend: "anthropic", model: "claude-opus-4-8"})

      {:ok, _} = Chat.create_message(conversation.id, %{role: :user, content: "list them"})

      {:ok, _} =
        Chat.create_message(conversation.id, %{
          role: :assistant,
          content_blocks: [
            %{"type" => "tool_use", "id" => nil, "name" => "list_companies", "input" => %{}}
          ]
        })

      {:ok, _} =
        Chat.create_message(conversation.id, %{
          role: :tool,
          content_blocks: [
            %{
              "type" => "tool_result",
              "tool_use_id" => nil,
              "name" => "list_companies",
              "content" => "[]"
            }
          ]
        })

      {:ok, _} = Chat.create_message(conversation.id, %{role: :assistant, content: "None."})
      {:ok, _} = Chat.create_message(conversation.id, %{role: :user, content: "again"})

      test_pid = self()

      Req.Test.stub(Equuleus.LLM.Backend.Anthropic, fn conn ->
        {:ok, raw_body, conn} = Plug.Conn.read_body(conn)
        send(test_pid, {:captured_messages, Jason.decode!(raw_body)["messages"]})
        Plug.Conn.send_resp(conn, 200, anthropic_end_turn())
      end)

      assert {:ok, ref, _task_pid} = Agent.run(conversation, self())
      assert_receive {:agent_done, ^ref}
      assert_receive {:captured_messages, messages}

      assert [
               %{"content" => "list them"},
               %{"content" => [%{"type" => "tool_use", "id" => id}]},
               %{"content" => [%{"type" => "tool_result", "tool_use_id" => id}]}
               | _rest
             ] = messages

      assert is_binary(id)
    end
  end

  # Gemini 3 400s when a replayed functionCall lacks its thoughtSignature.
  test "a Gemini function call's thought signature is persisted and replayed" do
    {:ok, conversation} =
      Chat.create_conversation(%{backend: "gemini", model: "gemini-3.5-flash"})

    {:ok, _} = Chat.create_message(conversation.id, %{role: :user, content: "companies?"})

    gemini_sse = fn events -> Enum.map_join(events, "", &"data: #{Jason.encode!(&1)}\n\n") end

    tool_turn =
      gemini_sse.([
        %{
          candidates: [
            %{
              content: %{
                role: "model",
                parts: [%{functionCall: %{name: "list_companies"}, thoughtSignature: "sig-xyz"}]
              },
              finishReason: "STOP"
            }
          ]
        }
      ])

    final_turn =
      gemini_sse.([
        %{candidates: [%{content: %{parts: [%{text: "None."}]}, finishReason: "STOP"}]}
      ])

    test_pid = self()
    counter = start_supervised!({Elixir.Agent, fn -> 0 end})

    Req.Test.stub(Equuleus.LLM.Backend.Gemini, fn conn ->
      {:ok, raw_body, conn} = Plug.Conn.read_body(conn)
      send(test_pid, {:captured_contents, Jason.decode!(raw_body)["contents"]})
      turn = Elixir.Agent.get_and_update(counter, &{&1, &1 + 1})
      Plug.Conn.send_resp(conn, 200, if(turn == 0, do: tool_turn, else: final_turn))
    end)

    assert {:ok, ref, _task_pid} = Agent.run(conversation, self())
    assert_receive {:agent_done, ^ref}, 1000

    assert_receive {:captured_contents, _first}
    assert_receive {:captured_contents, contents}

    assert [_user, %{"role" => "model", "parts" => [part]}, _function_response] = contents
    assert part["thoughtSignature"] == "sig-xyz"
    assert part["functionCall"]["name"] == "list_companies"

    assert [%{"thought_signature" => "sig-xyz"}] =
             conversation.id
             |> Chat.list_messages()
             |> Enum.find(&(&1.role == :assistant))
             |> Map.fetch!(:content_blocks)
  end

  test "an empty assistant turn (e.g. a failed stream) is left out of the rebuilt history" do
    {:ok, conversation} = Chat.create_conversation(%{backend: "ollama", model: "qwen3"})
    {:ok, _} = Chat.create_message(conversation.id, %{role: :user, content: "q1"})
    {:ok, _} = Chat.create_message(conversation.id, %{role: :assistant, content: nil})
    {:ok, _} = Chat.create_message(conversation.id, %{role: :user, content: "q2"})

    stub_ollama_turns([ollama_final_turn("ok")])

    assert {:ok, ref, _task_pid} = Agent.run(conversation, self())
    assert_receive {:agent_done, ^ref}
    assert_receive {:captured_messages, messages}

    assert Enum.map(messages, &{&1["role"], &1["content"]}) == [{"user", "q1"}, {"user", "q2"}]
  end

  test "starting a second run for a conversation cancels the first" do
    {:ok, conversation} = Chat.create_conversation(%{backend: "ollama", model: "qwen3"})
    {:ok, _user} = Chat.create_message(conversation.id, %{role: :user, content: "hi"})

    test_pid = self()

    Req.Test.stub(Equuleus.LLM.Backend.Ollama, fn conn ->
      send(test_pid, {:stream_started, self()})
      Process.sleep(:infinity)
      conn
    end)

    assert {:ok, _ref, first_pid} = Agent.run(conversation, self())
    first_monitor = Process.monitor(first_pid)

    # Only cancel once the first run is parked waiting on its stream: killing
    # it mid-query would drop the shared sandbox connection and leave SQLite's
    # write lock held for the next test.
    assert_receive {:stream_started, _stream_pid}, 1000

    assert {:ok, second_ref, second_pid} = Agent.run(conversation, self())

    assert_receive {:DOWN, ^first_monitor, :process, ^first_pid, _reason}, 1000
    assert Process.alive?(second_pid)
    assert %{ref: ^second_ref} = Chat.active_agent_run(conversation.id)

    # Same reason as above: let the second run reach its stream before the
    # on_exit cancellation terminates it.
    assert_receive {:stream_started, _stream_pid}, 1000
  end

  defp anthropic_end_turn do
    sse([
      {"message_start", %{type: "message_start", message: %{usage: %{input_tokens: 1}}}},
      {"content_block_start",
       %{type: "content_block_start", index: 0, content_block: %{type: "text", text: "Done."}}},
      {"message_delta",
       %{type: "message_delta", delta: %{stop_reason: "end_turn"}, usage: %{output_tokens: 1}}}
    ])
  end
end
