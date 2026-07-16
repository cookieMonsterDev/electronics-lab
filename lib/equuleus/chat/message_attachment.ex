defmodule Equuleus.Chat.MessageAttachment do
  @moduledoc """
  Links a chat message to a `:chat_upload` document ingested into the RAG
  knowledge base — see `Equuleus.RAG.ingest_chat_upload/4` and
  `EquuleusWeb.ChatLive`'s composer.
  """
  use Ecto.Schema
  import Ecto.Changeset

  schema "message_attachments" do
    field :filename, :string
    field :mime_type, :string

    belongs_to :message, Equuleus.Chat.Message
    belongs_to :document, Equuleus.RAG.Document

    timestamps()
  end

  @doc false
  def changeset(attachment, attrs) do
    attachment
    |> cast(attrs, [:message_id, :document_id, :filename, :mime_type])
    |> validate_required([:message_id, :document_id, :filename])
    |> assoc_constraint(:message)
    |> assoc_constraint(:document)
    |> foreign_key_constraint(:message_id)
    |> foreign_key_constraint(:document_id)
  end
end
