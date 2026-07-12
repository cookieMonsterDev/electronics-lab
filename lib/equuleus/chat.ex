defmodule Equuleus.Chat do
  @moduledoc """
  Conversations and messages for the chat UI. Message history round-trips
  through `Equuleus.Chat.Agent`, which converts these DB rows to/from each
  LLM backend's wire format.
  """

  import Ecto.Query, warn: false

  alias Equuleus.Chat.Conversation
  alias Equuleus.Chat.Message
  alias Equuleus.Chat.MessageAttachment
  alias Equuleus.LLM
  alias Equuleus.Repo

  @doc "Lists conversations, most recently active first."
  def list_conversations do
    # updated_at has second-level precision, so ties (two conversations
    # touched in the same second) fall back to id — otherwise their order
    # would depend on SQLite's arbitrary tie-breaking.
    Conversation |> order_by([c], desc: c.updated_at, desc: c.id) |> Repo.all()
  end

  def get_conversation!(id), do: Repo.get!(Conversation, id)

  @doc "Builds a changeset for form rendering."
  def change_conversation(%Conversation{} = conversation \\ %Conversation{}, attrs \\ %{}) do
    Conversation.changeset(conversation, attrs)
  end

  @doc """
  Creates a conversation, defaulting `:backend`/`:model`/`:title` when not
  given in `attrs`.
  """
  def create_conversation(attrs \\ %{}) do
    %Conversation{}
    |> Conversation.changeset(Map.merge(default_conversation_attrs(), attrs))
    |> Repo.insert()
  end

  defp default_conversation_attrs do
    backend = LLM.default_backend()
    %{title: "New conversation", backend: backend, model: LLM.default_model(backend)}
  end

  def update_conversation(%Conversation{} = conversation, attrs) do
    conversation |> Conversation.changeset(attrs) |> Repo.update()
  end

  def delete_conversation(%Conversation{} = conversation), do: Repo.delete(conversation)

  @doc "Bumps a conversation's `updated_at` so it sorts to the top of the sidebar."
  def touch_conversation(%Conversation{id: id}) do
    now = NaiveDateTime.truncate(NaiveDateTime.utc_now(), :second)
    Repo.update_all(from(c in Conversation, where: c.id == ^id), set: [updated_at: now])
  end

  @doc "Lists a conversation's messages in turn order."
  def list_messages(conversation_id) do
    Message
    |> where([m], m.conversation_id == ^conversation_id)
    |> order_by([m], asc: m.inserted_at, asc: m.id)
    |> Repo.all()
  end

  @doc "Appends a message to a conversation."
  def create_message(conversation_id, attrs) do
    %Message{}
    |> Message.changeset(Map.put(attrs, :conversation_id, conversation_id))
    |> Repo.insert()
  end

  @doc """
  Links a `:chat_upload` document (see `Equuleus.RAG.ingest_chat_upload/4`)
  to the message its file was attached to.
  """
  def create_attachment(message_id, document_id, filename, mime_type \\ nil) do
    %MessageAttachment{}
    |> MessageAttachment.changeset(%{
      message_id: message_id,
      document_id: document_id,
      filename: filename,
      mime_type: mime_type
    })
    |> Repo.insert()
  end

  @doc "Lists a message's attachments."
  def list_attachments(message_id) do
    MessageAttachment
    |> where([a], a.message_id == ^message_id)
    |> Repo.all()
  end
end
