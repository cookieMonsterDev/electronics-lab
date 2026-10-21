defmodule EquuleusWeb.ChatLiveTest do
  # SQLite's Sandbox mode doesn't isolate concurrent transactions the way
  # Postgres does (see Equuleus.DataCase's moduledoc), so this runs serialized.
  use EquuleusWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Equuleus.Chat
  alias Equuleus.Chat.Conversation
  alias Equuleus.Chat.Message
  alias Equuleus.Companies
  alias Equuleus.Config
  alias Equuleus.LLM
  alias Equuleus.Repo
  alias Equuleus.Settings

  setup do
    # Agents outlive ChatLive (reattach via RunTracker). Cancel leftovers
    # before wiping rows so orphaned tasks cannot hold the SQLite writer
    # after the previous test's sandbox owner exits.
    Chat.cancel_all_agent_runs()
    on_exit(&Chat.cancel_all_agent_runs/0)

    # Committed leftovers in equuleus_test.db are still visible under the
    # SQLite sandbox owner — clear chat rows and pin the backend so stubs
    # targeting Anthropic (the documented default) actually get hit.
    Repo.delete_all(Message)
    Repo.delete_all(Conversation)
    Settings.put(Config.settings_key(LLM, :default_backend), "anthropic")
    :ok
  end

  # A brand-new conversation defaults to the "anthropic" backend (see
  # Equuleus.LLM.default_backend/0), so the "first message" flow needs an
  # Anthropic SSE stub, not an Ollama one.
  defp anthropic_sse(events) do
    Enum.map_join(events, "", fn {event, data} ->
      "event: #{event}\ndata: #{Jason.encode!(data)}\n\n"
    end)
  end

  defp stub_anthropic_reply(text) do
    body =
      anthropic_sse([
        {"content_block_start",
         %{type: "content_block_start", index: 0, content_block: %{type: "text", text: ""}}},
        {"content_block_delta",
         %{type: "content_block_delta", index: 0, delta: %{type: "text_delta", text: text}}},
        {"message_delta", %{type: "message_delta", delta: %{stop_reason: "end_turn"}}},
        {"message_stop", %{type: "message_stop"}}
      ])

    Req.Test.stub(Equuleus.LLM.Backend.Anthropic, fn conn ->
      Plug.Conn.send_resp(conn, 200, body)
    end)
  end

  test "renders the empty state with a New chat action", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")

    assert has_element?(view, "#messages-empty")
    assert has_element?(view, "#new-conversation")
    assert has_element?(view, "#conversation-search")
  end

  test "filters conversations in the sidebar by title", %{conn: conn} do
    {:ok, keep} = Chat.create_conversation(%{title: "NVIDIA earnings"})
    {:ok, _drop} = Chat.create_conversation(%{title: "Apple outlook"})

    {:ok, view, _html} = live(conn, ~p"/")

    assert has_element?(view, "#conversation-#{keep.id}", "NVIDIA earnings")
    assert has_element?(view, "#conversations", "Apple outlook")

    view
    |> element("#conversation-search")
    |> render_change(%{"q" => "nvidia"})

    assert has_element?(view, "#conversation-#{keep.id}", "NVIDIA earnings")
    refute has_element?(view, "#conversations", "Apple outlook")
  end

  test "renders a scenario picker defaulting to the default prompt preset, hidden once a conversation is loaded",
       %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")

    assert has_element?(view, "#prompt-preset-picker")
    assert has_element?(view, "#prompt-preset-picker option[selected]", "Financial research")

    {:ok, conversation} = Chat.create_conversation()
    {:ok, view, _html} = live(conn, ~p"/conversations/#{conversation.id}")

    refute has_element?(view, "#prompt-preset-picker")
  end

  test "picking a non-default preset sets system_prompt_override on the created conversation",
       %{conn: conn} do
    {:ok, preset} =
      Chat.create_prompt_preset(%{name: "Casual", content: "You are a casual chat buddy."})

    stub_anthropic_reply("Hi!")

    {:ok, view, _html} = live(conn, ~p"/")

    view
    |> element("#prompt-preset-form")
    |> render_change(%{"prompt_preset_id" => to_string(preset.id)})

    view
    |> element("form[phx-submit='send_message']")
    |> render_submit(%{"text" => "hello"})

    [conversation] = Chat.list_conversations()
    assert conversation.system_prompt_override == "You are a casual chat buddy."
  end

  test "picking the default preset (or leaving the picker untouched) leaves system_prompt_override nil",
       %{conn: conn} do
    stub_anthropic_reply("Hi!")

    {:ok, view, _html} = live(conn, ~p"/")

    view
    |> element("form[phx-submit='send_message']")
    |> render_submit(%{"text" => "hello"})

    [conversation] = Chat.list_conversations()
    assert conversation.system_prompt_override == nil
  end

  test "sending the first message creates a conversation, titles it, and streams a reply", %{
    conn: conn
  } do
    stub_anthropic_reply("Hello there!")

    {:ok, view, _html} = live(conn, ~p"/")

    view
    |> element("form[phx-submit='send_message']")
    |> render_submit(%{"text" => "What is NVDA's revenue?"})

    [conversation] = Chat.list_conversations()
    assert conversation.title =~ "What is NVDA"
    assert_patch(view, ~p"/conversations/#{conversation.id}")
    assert render(view) =~ "revenue"

    # The Stop button going away is the LiveView's own signal that the turn
    # (including persistence) is fully done — waiting on that instead of
    # polling the DB directly avoids a race with the agent's Task, which
    # sends its messages only after committing the assistant's message.
    eventually(fn -> not has_element?(view, "#stop-generation") end)

    [_user, assistant] = Chat.list_messages(conversation.id)
    assert assistant.role == :assistant
    assert assistant.content == "Hello there!"

    assert render(view) =~ "Hello there!"
  end

  test "the composer keeps a stable id and is reset by the client only after an accepted send",
       %{conn: conn} do
    stub_anthropic_reply("Hello there!")

    {:ok, view, _html} = live(conn, ~p"/")
    assert has_element?(view, "form#composer textarea#composer-input")

    view
    |> element("form[phx-submit='send_message']")
    |> render_submit(%{"text" => "first"})

    assert_push_event(view, "composer:reset", %{})
    assert_push_event(view, "chat:scroll-bottom", %{})
    assert has_element?(view, "form#composer textarea#composer-input:not([disabled])")

    eventually(fn -> not has_element?(view, "#stop-generation") end)
    assert has_element?(view, "form#composer textarea#composer-input")
  end

  defp stub_anthropic_reply_with_usage(text, input_tokens, output_tokens) do
    body =
      Enum.map_join(
        [
          {"message_start",
           %{type: "message_start", message: %{usage: %{input_tokens: input_tokens}}}},
          {"content_block_start",
           %{type: "content_block_start", index: 0, content_block: %{type: "text", text: ""}}},
          {"content_block_delta",
           %{type: "content_block_delta", index: 0, delta: %{type: "text_delta", text: text}}},
          {"message_delta",
           %{
             type: "message_delta",
             delta: %{stop_reason: "end_turn"},
             usage: %{output_tokens: output_tokens}
           }},
          {"message_stop", %{type: "message_stop"}}
        ],
        "",
        fn {event, data} -> "event: #{event}\ndata: #{Jason.encode!(data)}\n\n" end
      )

    Req.Test.stub(Equuleus.LLM.Backend.Anthropic, fn conn ->
      Plug.Conn.send_resp(conn, 200, body)
    end)
  end

  test "shows accumulated token usage and a cost estimate for a priced model", %{conn: conn} do
    stub_anthropic_reply_with_usage("Hi!", 100, 20)

    {:ok, view, _html} = live(conn, ~p"/")

    view
    |> element("form[phx-submit='send_message']")
    |> render_submit(%{"text" => "hi"})

    eventually(fn -> not has_element?(view, "#stop-generation") end)

    assert has_element?(view, "#token-usage", "100 in")
    assert has_element?(view, "#token-usage", "20 out")
    assert render(view) =~ "~$"
  end

  test "shows no cost estimate for an unpriced (local) model", %{conn: conn} do
    {:ok, conversation} = Chat.create_conversation(%{backend: "ollama"})
    {:ok, _} = Chat.create_message(conversation.id, %{role: :user, content: "hi"})

    {:ok, _} =
      Chat.create_message(conversation.id, %{
        role: :assistant,
        content: "hello",
        input_tokens: 10,
        output_tokens: 5
      })

    {:ok, view, _html} = live(conn, ~p"/conversations/#{conversation.id}")

    assert has_element?(view, "#token-usage", "10 in")
    assert has_element?(view, "#token-usage", "5 out")
    refute render(view) =~ "~$"
  end

  test "links a [source:N] citation to its document instead of showing the raw marker", %{
    conn: conn
  } do
    {:ok, company} =
      Companies.create_company(%{cik: "1045810", name: "NVIDIA Corp", ticker: "NVDA"})

    tool_call_turn =
      Enum.map_join(
        [
          %{
            message: %{
              role: "assistant",
              content: "",
              tool_calls: [
                %{
                  function: %{
                    name: "search_knowledge_base",
                    arguments: %{query: "GPUs", ticker: "NVDA"}
                  }
                }
              ]
            },
            done: false
          },
          %{message: %{role: "assistant", content: ""}, done: true, done_reason: "stop"}
        ],
        "\n",
        &Jason.encode!/1
      )

    final_turn =
      Enum.map_join(
        [
          %{
            message: %{
              role: "assistant",
              content: "NVIDIA designs GPUs. [source:1]"
            },
            done: false
          },
          %{message: %{role: "assistant", content: ""}, done: true, done_reason: "stop"}
        ],
        "\n",
        &Jason.encode!/1
      )

    counter = start_supervised!({Elixir.Agent, fn -> 0 end})

    Req.Test.stub(Equuleus.LLM.Backend.Ollama, fn conn ->
      if String.contains?(conn.request_path, "embed") do
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        %{"input" => input} = Jason.decode!(body)

        Req.Test.json(conn, %{
          "embeddings" => Enum.map(input, fn _ -> List.duplicate(0.1, 768) end)
        })
      else
        turn = Elixir.Agent.get_and_update(counter, &{&1, &1 + 1})
        body = if turn == 0, do: tool_call_turn, else: final_turn
        Plug.Conn.send_resp(conn, 200, body)
      end
    end)

    {:ok, _document, :inserted} =
      case Equuleus.RAG.ingest_filing(
             %{
               id: 1,
               company_id: company.id,
               form: "10-K",
               filing_date: ~D[2026-02-25],
               report_date: ~D[2026-01-25],
               primary_doc_url: "https://example.com/nvda.htm"
             },
             "<html><body><p>NVIDIA designs GPUs for gaming and AI.</p></body></html>"
           ) do
        {:ok, {document, status}} -> {:ok, document, status}
      end

    {:ok, conversation} = Chat.create_conversation(%{backend: "ollama", model: "qwen3"})

    {:ok, view, _html} = live(conn, ~p"/conversations/#{conversation.id}")

    view
    |> element("form[phx-submit='send_message']")
    |> render_submit(%{"text" => "What does NVDA say about GPUs?"})

    eventually(fn -> not has_element?(view, "#stop-generation") end)

    assert has_element?(view, "a[href='https://example.com/nvda.htm']", "1")
    refute render(view) =~ "[source:1]"
  end

  test "visiting a non-numeric conversation id redirects home with a flash instead of crashing",
       %{
         conn: conn
       } do
    assert {:error, {:live_redirect, %{to: "/"}}} =
             result = live(conn, ~p"/conversations/not-a-number")

    assert {:ok, _view, html} = follow_redirect(result, conn)
    assert html =~ "could not be found"
  end

  test "visiting a numeric but nonexistent conversation id redirects home with a flash instead of crashing",
       %{conn: conn} do
    assert {:error, {:live_redirect, %{to: "/"}}} =
             result = live(conn, ~p"/conversations/999999")

    assert {:ok, _view, html} = follow_redirect(result, conn)
    assert html =~ "could not be found"
  end

  test "deleting a conversation already deleted from another tab shows a flash instead of crashing",
       %{conn: conn} do
    {:ok, conversation} = Chat.create_conversation()
    {:ok, view, _html} = live(conn, ~p"/")

    {:ok, _} = Chat.delete_conversation(conversation)

    view
    |> element("button[phx-click='delete_conversation'][phx-value-id='#{conversation.id}']")
    |> render_click()

    assert render(view) =~ "no longer exists"
  end

  test "the backend picker rejects an unrecognized backend value instead of crashing", %{
    conn: conn
  } do
    {:ok, conversation} = Chat.create_conversation(%{backend: "anthropic"})

    {:ok, view, _html} = live(conn, ~p"/conversations/#{conversation.id}")

    view
    |> element("#backend-form")
    |> render_change(%{"backend" => "made-up"})

    assert render(view) =~ "Unknown backend"
    assert Chat.get_conversation(conversation.id).backend == "anthropic"
  end

  test "loading an existing conversation renders its message history", %{conn: conn} do
    {:ok, conversation} = Chat.create_conversation(%{title: "NVDA chat"})
    {:ok, _} = Chat.create_message(conversation.id, %{role: :user, content: "Hi there"})

    {:ok, _} =
      Chat.create_message(conversation.id, %{role: :assistant, content: "How can I help?"})

    {:ok, view, html} = live(conn, ~p"/conversations/#{conversation.id}")

    assert html =~ "NVDA chat"
    assert render(view) =~ "Hi there"
    assert render(view) =~ "How can I help?"
  end

  test "the backend picker updates the conversation's backend and default model", %{conn: conn} do
    {:ok, conversation} = Chat.create_conversation(%{backend: "anthropic"})

    {:ok, view, _html} = live(conn, ~p"/conversations/#{conversation.id}")

    view
    |> element("#backend-form")
    |> render_change(%{"backend" => "ollama"})

    updated = Chat.get_conversation(conversation.id)
    assert updated.backend == "ollama"
    assert updated.model == Equuleus.LLM.default_model("ollama")
  end

  test "deleting the active conversation navigates back to the new-chat state", %{conn: conn} do
    {:ok, conversation} = Chat.create_conversation()

    {:ok, view, _html} = live(conn, ~p"/conversations/#{conversation.id}")

    view
    |> element("button[phx-click='delete_conversation'][phx-value-id='#{conversation.id}']")
    |> render_click()

    assert_patch(view, ~p"/")
    assert Chat.list_conversations() == []
  end

  test "deleting a conversation from the sidebar asks for confirmation naming it", %{conn: conn} do
    {:ok, conversation} = Chat.create_conversation(%{title: "Quarterly notes"})

    {:ok, view, _html} = live(conn, ~p"/")

    assert has_element?(
             view,
             "button[phx-value-id='#{conversation.id}'][data-confirm*='Quarterly notes']"
           )
  end

  test "the sidebar shows an empty state when there are no conversations or no matches", %{
    conn: conn
  } do
    {:ok, view, _html} = live(conn, ~p"/")
    assert has_element?(view, "#conversations-empty", "No conversations yet.")

    {:ok, _conversation} = Chat.create_conversation(%{title: "Quarterly notes"})
    {:ok, view, _html} = live(conn, ~p"/")
    refute has_element?(view, "#conversations-empty")

    view |> element("#conversation-search") |> render_change(%{"q" => "zzz"})
    assert has_element?(view, "#conversations-empty", "No conversations match your search.")
  end

  test "returning via Chat menu restores the open conversation", %{conn: conn} do
    {:ok, conversation} = Chat.create_conversation(%{title: "Remembered chat"})
    {:ok, _} = Chat.create_message(conversation.id, %{role: :user, content: "Hello there"})

    {:ok, view, _html} = live(conn, ~p"/conversations/#{conversation.id}")
    assert Chat.remembered_conversation_id() == conversation.id
    assert has_element?(view, "h1", "Remembered chat")

    {:ok, view, _html} =
      view
      |> element("#menu-companies")
      |> render_click()
      |> follow_redirect(conn, ~p"/companies")

    assert has_element?(view, "#menu-chat[href='/conversations/#{conversation.id}']")

    {:ok, view, html} =
      view
      |> element("#menu-chat")
      |> render_click()
      |> follow_redirect(conn, ~p"/conversations/#{conversation.id}")

    assert has_element?(view, "h1", "Remembered chat")
    assert html =~ "Hello there"
  end

  test "New chat clears remembrance so Chat menu returns to the empty composer", %{conn: conn} do
    {:ok, conversation} = Chat.create_conversation(%{title: "Remembered chat"})

    {:ok, view, _html} = live(conn, ~p"/conversations/#{conversation.id}")
    assert Chat.remembered_conversation_id() == conversation.id
    assert has_element?(view, "#menu-chat[href='/conversations/#{conversation.id}']")

    {:ok, view, _html} =
      view
      |> element("#new-conversation")
      |> render_click()
      |> follow_redirect(conn, ~p"/")

    assert Chat.remembered_conversation_id() == nil
    assert has_element?(view, "#messages-empty")
    assert has_element?(view, "#menu-chat[href='/']")
  end

  test "attaching a file ingests it as a chat_upload document and references it in the message",
       %{conn: conn} do
    stub_anthropic_reply("Got it.")

    stub_ollama_embeddings()

    {:ok, view, _html} = live(conn, ~p"/")

    upload =
      file_input(view, "form[phx-submit='send_message']", :attachment, [
        %{
          last_modified: 1_594_171_879_000,
          name: "notes.txt",
          content: "Some attached notes about NVDA.",
          size: byte_size("Some attached notes about NVDA."),
          type: "text/plain"
        }
      ])

    assert render_upload(upload, "notes.txt") =~ "notes.txt"

    view
    |> element("form[phx-submit='send_message']")
    |> render_submit(%{"text" => "check this file"})

    [conversation] = Chat.list_conversations()
    eventually(fn -> not has_element?(view, "#stop-generation") end)

    [user_message, _assistant] = Chat.list_messages(conversation.id)
    assert user_message.content =~ "[Attached: notes.txt]"

    assert [attachment] =
             Repo.all_by(Equuleus.Chat.MessageAttachment, message_id: user_message.id)

    assert attachment.filename == "notes.txt"

    assert {:ok, [%{chunk: chunk}]} =
             Equuleus.RAG.search("attached notes", source_type: :chat_upload)

    assert chunk.text =~ "Some attached notes about NVDA."
  end

  test "sending only an attachment (no text) still creates a message and titles the conversation",
       %{conn: conn} do
    stub_anthropic_reply("Got it.")

    stub_ollama_embeddings()

    {:ok, view, _html} = live(conn, ~p"/")

    upload =
      file_input(view, "form[phx-submit='send_message']", :attachment, [
        %{
          last_modified: 1_594_171_879_000,
          name: "report.txt",
          content: "Quarterly report contents.",
          size: byte_size("Quarterly report contents."),
          type: "text/plain"
        }
      ])

    render_upload(upload, "report.txt")

    view
    |> element("form[phx-submit='send_message']")
    |> render_submit(%{"text" => ""})

    [conversation] = Chat.list_conversations()
    assert conversation.title =~ "report.txt"

    eventually(fn -> not has_element?(view, "#stop-generation") end)

    [user_message, _assistant] = Chat.list_messages(conversation.id)
    assert user_message.content == "[Attached: report.txt]"
  end

  test "an attachment ingest failure surfaces a flash instead of failing silently", %{conn: conn} do
    stub_anthropic_reply("Got it.")

    Req.Test.stub(Equuleus.LLM.Backend.Ollama, fn conn ->
      conn |> Plug.Conn.put_status(500) |> Req.Test.json(%{"error" => "embed boom"})
    end)

    {:ok, view, _html} = live(conn, ~p"/")

    upload =
      file_input(view, "form[phx-submit='send_message']", :attachment, [
        %{
          last_modified: 1_594_171_879_000,
          name: "notes.txt",
          content: "Some attached notes about NVDA.",
          size: byte_size("Some attached notes about NVDA."),
          type: "text/plain"
        }
      ])

    render_upload(upload, "notes.txt")

    view
    |> element("form[phx-submit='send_message']")
    |> render_submit(%{"text" => "check this file"})

    eventually(fn -> render(view) =~ "process attachment" end)

    [conversation] = Chat.list_conversations()
    [user_message, _assistant] = Chat.list_messages(conversation.id)
    assert Repo.all_by(Equuleus.Chat.MessageAttachment, message_id: user_message.id) == []
  end

  test "shows an inline error bubble when the backend fails", %{conn: conn} do
    {:ok, conversation} = Chat.create_conversation(%{backend: "ollama", model: "qwen3"})

    Req.Test.stub(Equuleus.LLM.Backend.Ollama, fn conn ->
      conn |> Plug.Conn.put_status(500) |> Req.Test.json(%{"error" => "boom"})
    end)

    {:ok, view, _html} = live(conn, ~p"/conversations/#{conversation.id}")

    view
    |> element("form[phx-submit='send_message']")
    |> render_submit(%{"text" => "hi"})

    eventually(fn -> has_element?(view, "[data-role='error']") end)
    refute has_element?(view, "#stop-generation")
    assert render(view) =~ "boom"
    # The inline error bubble is the only report — no duplicate toast.
    refute has_element?(view, "#flash-error")
  end

  test "shows a user-friendly timeout message in the thread", %{conn: conn} do
    Application.put_env(:equuleus, Equuleus.Chat.Agent, stream_timeout: 50)
    on_exit(fn -> Application.delete_env(:equuleus, Equuleus.Chat.Agent) end)

    {:ok, conversation} = Chat.create_conversation(%{backend: "ollama", model: "qwen3"})

    Req.Test.stub(Equuleus.LLM.Backend.Ollama, fn conn ->
      Process.sleep(:infinity)
      conn
    end)

    {:ok, view, _html} = live(conn, ~p"/conversations/#{conversation.id}")

    view
    |> element("form[phx-submit='send_message']")
    |> render_submit(%{"text" => "hi"})

    eventually(fn -> render(view) =~ "took too long to respond" end)
    refute has_element?(view, "#stop-generation")
    assert has_element?(view, "[data-role='error']")
  end

  test "shows a truncation notice instead of a clean finish when the model hits its token limit",
       %{conn: conn} do
    {:ok, conversation} = Chat.create_conversation(%{backend: "ollama", model: "qwen3"})

    body =
      Jason.encode!(%{
        message: %{role: "assistant", content: "this got cut off"},
        done: true,
        done_reason: "length"
      })

    Req.Test.stub(Equuleus.LLM.Backend.Ollama, fn conn ->
      Plug.Conn.send_resp(conn, 200, body)
    end)

    {:ok, view, _html} = live(conn, ~p"/conversations/#{conversation.id}")

    view
    |> element("form[phx-submit='send_message']")
    |> render_submit(%{"text" => "hi"})

    eventually(fn -> has_element?(view, "[data-role='error']") end)
    assert render(view) =~ "this got cut off"
    refute has_element?(view, "#stop-generation")
    assert has_element?(view, "[data-role='error']")
  end

  test "highlights the active conversation in the sidebar", %{conn: conn} do
    {:ok, one} = Chat.create_conversation(%{title: "First chat"})
    {:ok, two} = Chat.create_conversation(%{title: "Second chat"})

    {:ok, view, _html} = live(conn, ~p"/conversations/#{two.id}")

    assert has_element?(view, "#conversation-#{two.id} a[aria-current='page']")
    refute has_element?(view, "#conversation-#{one.id} a[aria-current='page']")

    view
    |> element("#conversation-#{one.id} a")
    |> render_click()

    assert_patch(view, ~p"/conversations/#{one.id}")
    assert has_element?(view, "#conversation-#{one.id} a[aria-current='page']")
    refute has_element?(view, "#conversation-#{two.id} a[aria-current='page']")
  end

  test "shows a thinking indicator while waiting for the first token", %{conn: conn} do
    parent = self()

    Req.Test.stub(Equuleus.LLM.Backend.Anthropic, fn conn ->
      send(parent, {:anthropic_waiting, self()})

      receive do
        :release_stream -> :ok
      after
        5_000 -> raise "timed out waiting to release Anthropic stub"
      end

      body =
        Enum.map_join(
          [
            {"content_block_start",
             %{type: "content_block_start", index: 0, content_block: %{type: "text", text: ""}}},
            {"content_block_delta",
             %{type: "content_block_delta", index: 0, delta: %{type: "text_delta", text: "Done"}}},
            {"message_delta", %{type: "message_delta", delta: %{stop_reason: "end_turn"}}},
            {"message_stop", %{type: "message_stop"}}
          ],
          "",
          fn {event, data} -> "event: #{event}\ndata: #{Jason.encode!(data)}\n\n" end
        )

      Plug.Conn.send_resp(conn, 200, body)
    end)

    {:ok, view, _html} = live(conn, ~p"/")

    view
    |> element("form[phx-submit='send_message']")
    |> render_submit(%{"text" => "hello"})

    assert_receive {:anthropic_waiting, request_pid}, 2_000
    eventually(fn -> has_element?(view, "[data-role='thinking']") end)
    # Typing stays possible while the reply streams; only Send turns into Stop.
    refute has_element?(view, "textarea[name='text'][disabled]")
    refute has_element?(view, "button[aria-label='Send message']")
    assert has_element?(view, "#stop-generation")
    assert has_element?(view, "input[type='file'][disabled]")
    assert has_element?(view, "label[title='Attach a file'][aria-disabled]")

    send(request_pid, :release_stream)

    eventually(fn -> not has_element?(view, "#stop-generation") end)
    refute has_element?(view, "[data-role='thinking']")
    refute has_element?(view, "input[type='file'][disabled]")
    assert render(view) =~ "Done"
  end

  test "keeps generation running across Chat → Companies → Chat remount", %{conn: conn} do
    parent = self()

    Req.Test.stub(Equuleus.LLM.Backend.Anthropic, fn conn ->
      send(parent, {:anthropic_waiting, self()})

      receive do
        :release_stream -> :ok
      after
        5_000 -> raise "timed out waiting to release Anthropic stub"
      end

      body =
        Enum.map_join(
          [
            {"content_block_start",
             %{type: "content_block_start", index: 0, content_block: %{type: "text", text: ""}}},
            {"content_block_delta",
             %{
               type: "content_block_delta",
               index: 0,
               delta: %{type: "text_delta", text: "Still here"}
             }},
            {"message_delta", %{type: "message_delta", delta: %{stop_reason: "end_turn"}}},
            {"message_stop", %{type: "message_stop"}}
          ],
          "",
          fn {event, data} -> "event: #{event}\ndata: #{Jason.encode!(data)}\n\n" end
        )

      Plug.Conn.send_resp(conn, 200, body)
    end)

    {:ok, view, _html} = live(conn, ~p"/")

    view
    |> element("form[phx-submit='send_message']")
    |> render_submit(%{"text" => "hello"})

    assert_receive {:anthropic_waiting, request_pid}, 2_000
    eventually(fn -> has_element?(view, "[data-role='thinking']") end)

    eventually(fn -> match?([_ | _], Chat.list_conversations()) end)
    [%{id: conversation_id} | _] = Chat.list_conversations()
    assert Chat.active_agent_run(conversation_id)

    # Simulate primary-nav hop: CompaniesLive replaces ChatLive.
    {:ok, _companies_view, _html} = live(conn, ~p"/companies")
    assert Chat.active_agent_run(conversation_id)

    {:ok, view, _html} = live(conn, ~p"/conversations/#{conversation_id}")
    eventually(fn -> has_element?(view, "[data-role='thinking']") end)
    assert has_element?(view, "#stop-generation")

    send(request_pid, :release_stream)

    eventually(fn -> render(view) =~ "Still here" end)
    refute has_element?(view, "[data-role='thinking']")
    refute Chat.active_agent_run(conversation_id)
  end

  test "partial streamed text survives Chat → Companies → Chat remount", %{conn: conn} do
    parent = self()

    Req.Test.stub(Equuleus.LLM.Backend.Anthropic, fn conn ->
      send(parent, {:anthropic_waiting, self()})

      receive do
        :release_stream -> :ok
      after
        5_000 -> raise "timed out waiting to release Anthropic stub"
      end

      body =
        anthropic_sse([
          {"content_block_start",
           %{type: "content_block_start", index: 0, content_block: %{type: "text", text: ""}}},
          {"content_block_delta",
           %{
             type: "content_block_delta",
             index: 0,
             delta: %{type: "text_delta", text: "Partial answer"}
           }},
          {"message_delta", %{type: "message_delta", delta: %{stop_reason: "end_turn"}}},
          {"message_stop", %{type: "message_stop"}}
        ])

      Plug.Conn.send_resp(conn, 200, body)
    end)

    {:ok, view, _html} = live(conn, ~p"/")

    view
    |> element("form[phx-submit='send_message']")
    |> render_submit(%{"text" => "hello"})

    assert_receive {:anthropic_waiting, request_pid}, 2_000
    eventually(fn -> has_element?(view, "[data-role='thinking']") end)

    eventually(fn -> match?([_ | _], Chat.list_conversations()) end)
    [%{id: conversation_id} | _] = Chat.list_conversations()
    assert Chat.active_agent_run(conversation_id)

    # Simulate deltas that landed before the LiveView remounted — the tracker
    # is what ChatLive restores from on remount (Req.Test can't mid-stream).
    :ok = Equuleus.Chat.RunTracker.append_delta(conversation_id, 0, "Partial")

    eventually(fn ->
      match?(%{turn_texts: %{"turn-0" => "Partial"}}, Chat.active_agent_run(conversation_id))
    end)

    {:ok, _companies_view, _html} = live(conn, ~p"/companies")
    assert Chat.active_agent_run(conversation_id)

    {:ok, view, _html} = live(conn, ~p"/conversations/#{conversation_id}")
    eventually(fn -> render(view) =~ "Partial" end)
    assert has_element?(view, "#stop-generation")

    send(request_pid, :release_stream)

    # Tracker prefix is UI-only; the persisted turn is LLM text (" answer").
    # Remount survival is asserted above — here we only need a clean finish.
    eventually(fn ->
      has_element?(view, "[data-role='assistant']") and render(view) =~ "answer"
    end)

    refute has_element?(view, "[data-role='thinking']")
    refute Chat.active_agent_run(conversation_id)
  end

  test "stop generating still works after Chat → Companies → Chat remount", %{conn: conn} do
    parent = self()

    Req.Test.stub(Equuleus.LLM.Backend.Anthropic, fn conn ->
      send(parent, {:anthropic_waiting, self()})
      Process.sleep(:infinity)
      conn
    end)

    {:ok, view, _html} = live(conn, ~p"/")

    view
    |> element("form[phx-submit='send_message']")
    |> render_submit(%{"text" => "hello"})

    assert_receive {:anthropic_waiting, _request_pid}, 2_000
    eventually(fn -> has_element?(view, "#stop-generation") end)

    eventually(fn -> match?([_ | _], Chat.list_conversations()) end)
    [%{id: conversation_id} | _] = Chat.list_conversations()
    assert Chat.active_agent_run(conversation_id)

    {:ok, _companies_view, _html} = live(conn, ~p"/companies")
    assert Chat.active_agent_run(conversation_id)

    {:ok, view, _html} = live(conn, ~p"/conversations/#{conversation_id}")
    eventually(fn -> has_element?(view, "#stop-generation") end)

    view
    |> element("#stop-generation")
    |> render_click()

    eventually(fn -> not has_element?(view, "#stop-generation") end)
    refute has_element?(view, "[data-role='thinking']")
    refute Chat.active_agent_run(conversation_id)
  end

  test "stop generating cancels the in-flight agent task and restores the Send button", %{
    conn: conn
  } do
    parent = self()

    Req.Test.stub(Equuleus.LLM.Backend.Anthropic, fn conn ->
      send(parent, {:anthropic_waiting, self()})
      Process.sleep(:infinity)
      conn
    end)

    {:ok, view, _html} = live(conn, ~p"/")

    view
    |> element("form[phx-submit='send_message']")
    |> render_submit(%{"text" => "hello"})

    assert_receive {:anthropic_waiting, _request_pid}, 2_000
    eventually(fn -> has_element?(view, "#stop-generation") end)

    view
    |> element("#stop-generation")
    |> render_click()

    eventually(fn -> not has_element?(view, "#stop-generation") end)
    refute has_element?(view, "[data-role='thinking']")
  end

  test "stop in one tab clears streaming in another tab on the same conversation", %{
    conn: conn
  } do
    parent = self()

    Req.Test.stub(Equuleus.LLM.Backend.Anthropic, fn conn ->
      send(parent, {:anthropic_waiting, self()})
      Process.sleep(:infinity)
      conn
    end)

    {:ok, view, _html} = live(conn, ~p"/")

    view
    |> element("form[phx-submit='send_message']")
    |> render_submit(%{"text" => "hello"})

    assert_receive {:anthropic_waiting, _request_pid}, 2_000
    eventually(fn -> match?([_ | _], Chat.list_conversations()) end)
    [%{id: conversation_id} | _] = Chat.list_conversations()

    {:ok, other_view, _html} = live(conn, ~p"/conversations/#{conversation_id}")
    eventually(fn -> has_element?(other_view, "#stop-generation") end)
    assert has_element?(other_view, "[data-role='thinking']")

    view
    |> element("#stop-generation")
    |> render_click()

    eventually(fn -> not has_element?(other_view, "#stop-generation") end)
    refute has_element?(other_view, "[data-role='thinking']")
    refute has_element?(other_view, "[data-role='error']")
    refute has_element?(view, "[data-role='error']")
    refute Chat.active_agent_run(conversation_id)
  end

  test "sanitizes unsafe HTML in assistant markdown before rendering", %{conn: conn} do
    stub_anthropic_reply(~s{Hello <script>alert("xss")</script> **world**})

    {:ok, view, _html} = live(conn, ~p"/")

    view
    |> element("form[phx-submit='send_message']")
    |> render_submit(%{"text" => "hi"})

    eventually(fn -> not has_element?(view, "#stop-generation") end)

    html = render(view)
    refute html =~ "<script>"
    assert html =~ "Hello"
    assert html =~ "world"
  end

  test "tool-only turns show the tool pill and thinking, not an empty assistant bubble", %{
    conn: conn
  } do
    parent = self()
    {:ok, _company} = Companies.create_company(%{cik: "1045810", name: "NVIDIA", ticker: "NVDA"})

    tool_call_turn =
      Enum.map_join(
        [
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
        ],
        "\n",
        &Jason.encode!/1
      )

    final_turn =
      Enum.map_join(
        [
          %{
            message: %{role: "assistant", content: "NVDA revenue was $130.5B."},
            done: false
          },
          %{message: %{role: "assistant", content: ""}, done: true, done_reason: "stop"}
        ],
        "\n",
        &Jason.encode!/1
      )

    counter = start_supervised!({Elixir.Agent, fn -> 0 end})

    Req.Test.stub(Equuleus.LLM.Backend.Ollama, fn conn ->
      turn = Elixir.Agent.get_and_update(counter, &{&1, &1 + 1})

      if turn == 0 do
        Plug.Conn.send_resp(conn, 200, tool_call_turn)
      else
        send(parent, {:ollama_final_waiting, self()})

        receive do
          :release_final -> :ok
        after
          5_000 -> raise "timed out waiting to release final Ollama turn"
        end

        Plug.Conn.send_resp(conn, 200, final_turn)
      end
    end)

    {:ok, conversation} = Chat.create_conversation(%{backend: "ollama", model: "qwen3"})
    {:ok, view, _html} = live(conn, ~p"/conversations/#{conversation.id}")

    view
    |> element("form[phx-submit='send_message']")
    |> render_submit(%{"text" => "what is nvidia revenue?"})

    # After the tool-call turn, tools run and the follow-up stream is held —
    # expect the tool pill + thinking, never an empty assistant bubble.
    assert_receive {:ollama_final_waiting, request_pid}, 2_000

    eventually(fn ->
      has_element?(view, "[data-role='tool']", "Getting financial reports…")
    end)

    assert has_element?(view, "[data-role='thinking']")
    refute has_element?(view, "[data-role='assistant']")

    send(request_pid, :release_final)

    eventually(fn -> not has_element?(view, "#stop-generation") end)
    assert render(view) =~ "NVDA revenue was $130.5B."
    refute has_element?(view, "[data-role='thinking']")
    assert has_element?(view, "[data-role='tool']", "Getting financial reports…")
  end
end
