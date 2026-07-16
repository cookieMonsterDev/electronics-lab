defmodule Equuleus.Chat.Message do
  @moduledoc """
  One turn in a conversation. `content` holds plain assistant/user text;
  `content_blocks` holds anything structured — an assistant turn's tool_use
  blocks, or a `:tool` message's tool_result — as backend-neutral maps that
  `Equuleus.Chat.Agent` converts to/from each provider's wire format.
  """
  use Ecto.Schema
  import Ecto.Changeset

  schema "messages" do
    field :role, Ecto.Enum, values: [:user, :assistant, :tool, :system]
    field :content, :string
    field :content_blocks, {:array, :map}, default: []
    field :input_tokens, :integer
    field :output_tokens, :integer

    belongs_to :conversation, Equuleus.Chat.Conversation

    timestamps()
  end

  @doc false
  def changeset(message, attrs) do
    message
    |> cast(attrs, [
      :conversation_id,
      :role,
      :content,
      :content_blocks,
      :input_tokens,
      :output_tokens
    ])
    |> validate_required([:conversation_id, :role])
    |> assoc_constraint(:conversation)
    |> foreign_key_constraint(:conversation_id)
  end
end
