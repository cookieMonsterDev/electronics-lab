defmodule Equuleus.ChatTest do
  # SQLite's Sandbox mode doesn't isolate concurrent transactions the way
  # Postgres does (see Equuleus.DataCase's moduledoc), so this runs serialized.
  use Equuleus.DataCase, async: false

  alias Equuleus.Chat
  alias Equuleus.Chat.Conversation

  test "create_conversation/1 defaults backend/model/title when not given" do
    assert {:ok, conversation} = Chat.create_conversation()

    assert conversation.backend in Equuleus.LLM.backend_names()
    assert conversation.model != nil
    assert conversation.title == "New conversation"
  end

  test "create_conversation/1 respects explicit attrs" do
    assert {:ok, conversation} =
             Chat.create_conversation(%{backend: "ollama", model: "qwen3", title: "NVDA chat"})

    assert conversation.backend == "ollama"
    assert conversation.model == "qwen3"
    assert conversation.title == "NVDA chat"
  end

  test "create_conversation/1 defaults model to the given backend's own default, not the app default" do
    assert Equuleus.LLM.default_backend() == "anthropic"

    assert {:ok, conversation} = Chat.create_conversation(%{backend: "ollama"})

    assert conversation.backend == "ollama"
    assert conversation.model == Equuleus.LLM.default_model("ollama")
  end

  test "create_conversation/1 rejects an unknown backend" do
    assert {:error, changeset} = Chat.create_conversation(%{backend: "made-up", model: "x"})
    assert "is invalid" in errors_on(changeset).backend
  end

  test "remembered_conversation_id/0 tracks the last open conversation until cleared or deleted" do
    {:ok, conversation} = Chat.create_conversation(%{title: "remember me"})

    assert Chat.remembered_conversation_id() == nil

    assert :ok = Chat.remember_conversation(conversation.id)
    assert Chat.remembered_conversation_id() == conversation.id

    assert :ok = Chat.clear_remembered_conversation()
    assert Chat.remembered_conversation_id() == nil

    Chat.remember_conversation(conversation.id)
    {:ok, _} = Chat.delete_conversation(conversation)
    assert Chat.remembered_conversation_id() == nil
  end

  test "list_conversations/0 orders by most recently active" do
    {:ok, older} = Chat.create_conversation(%{title: "older"})
    {:ok, newer} = Chat.create_conversation(%{title: "newer"})

    # updated_at has second-level precision, so set explicit, well-separated
    # timestamps rather than relying on wall-clock timing between the two
    # inserts above (which could land in the same second).
    set_updated_at(older, ~N[2026-01-01 00:00:20])
    set_updated_at(newer, ~N[2026-01-01 00:00:10])

    assert Enum.map(Chat.list_conversations(), & &1.id) == [older.id, newer.id]

    Chat.touch_conversation(newer)

    assert Enum.map(Chat.list_conversations(), & &1.id) == [newer.id, older.id]
  end

  defp set_updated_at(%Conversation{id: id}, naive_datetime) do
    Repo.update_all(from(c in Conversation, where: c.id == ^id),
      set: [updated_at: naive_datetime]
    )
  end

  test "create_message/2 and list_messages/1 round-trip content and content_blocks" do
    {:ok, conversation} = Chat.create_conversation()

    {:ok, _user} = Chat.create_message(conversation.id, %{role: :user, content: "hi"})

    {:ok, _assistant} =
      Chat.create_message(conversation.id, %{
        role: :assistant,
        content: "checking",
        content_blocks: [%{"type" => "tool_use", "id" => "t1", "name" => "get_financials"}]
      })

    assert [user_message, assistant_message] = Chat.list_messages(conversation.id)
    assert user_message.role == :user
    assert user_message.content == "hi"
    assert assistant_message.role == :assistant
    assert [%{"type" => "tool_use", "id" => "t1"}] = assistant_message.content_blocks
  end

  test "delete_conversation/1 cascades to its messages" do
    {:ok, conversation} = Chat.create_conversation()
    {:ok, _message} = Chat.create_message(conversation.id, %{role: :user, content: "hi"})

    assert {:ok, _} = Chat.delete_conversation(conversation)
    assert Chat.list_messages(conversation.id) == []
  end

  test "delete_conversation/1 deletes its chat-upload documents but not other conversations'" do
    Req.Test.stub(Equuleus.LLM.Backend.Ollama, fn conn ->
      Req.Test.json(conn, %{"embeddings" => [List.duplicate(0.1, 768)]})
    end)

    {:ok, doomed} = Chat.create_conversation()
    {:ok, kept} = Chat.create_conversation()
    {:ok, doomed_message} = Chat.create_message(doomed.id, %{role: :user, content: "a"})
    {:ok, kept_message} = Chat.create_message(kept.id, %{role: :user, content: "b"})

    {:ok, {doomed_doc, :inserted}} =
      Equuleus.RAG.ingest_chat_upload(doomed_message, "a.txt", "Doomed upload.")

    {:ok, {kept_doc, :inserted}} =
      Equuleus.RAG.ingest_chat_upload(kept_message, "b.txt", "Kept upload.")

    assert {:ok, _} = Chat.delete_conversation(doomed)

    refute Repo.get(Equuleus.RAG.Document, doomed_doc.id)
    assert Repo.get(Equuleus.RAG.Document, kept_doc.id)
  end

  test "create_attachment/4 links a document to a message" do
    {:ok, conversation} = Chat.create_conversation()
    {:ok, message} = Chat.create_message(conversation.id, %{role: :user, content: "see attached"})

    Req.Test.stub(Equuleus.LLM.Backend.Ollama, fn conn ->
      Req.Test.json(conn, %{"embeddings" => [List.duplicate(0.1, 768)]})
    end)

    {:ok, {document, :inserted}} =
      Equuleus.RAG.ingest_chat_upload(message, "notes.txt", "Attached file contents.")

    assert {:ok, attachment} =
             Chat.create_attachment(message.id, document.id, "notes.txt", "text/plain")

    assert attachment.filename == "notes.txt"
    assert attachment.mime_type == "text/plain"
    assert attachment.message_id == message.id
    assert attachment.document_id == document.id
  end

  describe "prompt presets" do
    # The create_prompt_presets migration seeds one "Financial research"
    # preset marked default — every test here starts from that baseline.
    test "the seeded default preset exists after migrating" do
      assert [preset] = Chat.list_prompt_presets()
      assert preset.name == "Financial research"
      assert preset.is_default
      assert preset.content =~ "financial research assistant"
    end

    test "create_prompt_preset/1, get_prompt_preset/1, update_prompt_preset/2, and delete_prompt_preset/1 round-trip" do
      assert {:ok, preset} =
               Chat.create_prompt_preset(%{
                 name: "Casual",
                 description: "A relaxed tone",
                 content: "You are a laid-back assistant."
               })

      assert Chat.get_prompt_preset(preset.id).name == "Casual"

      assert {:ok, updated} = Chat.update_prompt_preset(preset, %{name: "Casual v2"})
      assert updated.name == "Casual v2"

      assert {:ok, _} = Chat.delete_prompt_preset(updated)
      assert Chat.get_prompt_preset(preset.id) == nil
    end

    test "create_prompt_preset/1 requires a name and content" do
      assert {:error, changeset} = Chat.create_prompt_preset(%{})
      errors = errors_on(changeset)
      assert "can't be blank" in errors.name
      assert "can't be blank" in errors.content
    end

    test "create_prompt_preset/1 with is_default true returns a changeset error when one already exists" do
      assert Chat.default_prompt_preset()

      assert {:error, changeset} =
               Chat.create_prompt_preset(%{
                 name: "Second default",
                 content: "x",
                 is_default: true
               })

      assert "has already been taken" in errors_on(changeset).is_default
    end

    test "list_prompt_presets/0 orders alphabetically by name" do
      {:ok, _zebra} = Chat.create_prompt_preset(%{name: "Zebra", content: "z"})
      {:ok, _apple} = Chat.create_prompt_preset(%{name: "Apple", content: "a"})

      assert Enum.map(Chat.list_prompt_presets(), & &1.name) == [
               "Apple",
               "Financial research",
               "Zebra"
             ]
    end

    test "default_prompt_preset/0 returns the one marked default, or nil if none is" do
      assert %{name: "Financial research"} = Chat.default_prompt_preset()

      Enum.each(Chat.list_prompt_presets(), &Chat.delete_prompt_preset/1)

      assert Chat.default_prompt_preset() == nil
    end

    test "set_default_prompt_preset/1 atomically unsets any other default" do
      seeded = Chat.default_prompt_preset()
      {:ok, casual} = Chat.create_prompt_preset(%{name: "Casual", content: "casual"})

      assert only_default(seeded)

      assert {:ok, _} = Chat.set_default_prompt_preset(casual)
      assert only_default(casual)

      assert {:ok, _} = Chat.set_default_prompt_preset(seeded)
      assert only_default(seeded)
    end

    # Asserts exactly one preset is marked default at a time, and that it's
    # `expected` — reloads from the DB rather than trusting in-memory
    # structs, so this actually exercises what `set_default_prompt_preset/1`
    # persisted.
    defp only_default(expected) do
      presets = Chat.list_prompt_presets()
      defaults = Enum.filter(presets, & &1.is_default)

      match?([%{id: _id}], defaults) and hd(defaults).id == expected.id
    end
  end

  test "collect_citations/1 indexes search tool sources by [source:N] number" do
    {:ok, conversation} = Chat.create_conversation(%{backend: "ollama"})

    {:ok, _tool} =
      Chat.create_message(conversation.id, %{
        role: :tool,
        content_blocks: [
          %{
            "type" => "tool_result",
            "tool_use_id" => "t1",
            "name" => "search_knowledge_base",
            "content" =>
              Jason.encode!(%{
                sources: [
                  %{source: 1, title: "10-K", url: "https://example.com/a"},
                  %{source: 2, title: "Note", url: nil}
                ]
              })
          }
        ]
      })

    assert %{
             1 => %{title: "10-K", url: "https://example.com/a"},
             2 => %{title: "Note", url: nil}
           } = Chat.collect_citations(Chat.list_messages(conversation.id))
  end
end
