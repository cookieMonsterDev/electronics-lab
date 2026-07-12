defmodule Equuleus.Chat.Conversation do
  @moduledoc """
  A chat thread: which backend/model answers it, an optional per-conversation
  system prompt override, and (via `messages`) its full turn history.
  """
  use Ecto.Schema
  import Ecto.Changeset

  schema "conversations" do
    field :title, :string
    field :backend, :string
    field :model, :string
    field :system_prompt_override, :string

    has_many :messages, Equuleus.Chat.Message

    timestamps()
  end

  @doc false
  def changeset(conversation, attrs) do
    conversation
    |> cast(attrs, [:title, :backend, :model, :system_prompt_override])
    |> validate_required([:backend, :model])
    |> validate_inclusion(:backend, Equuleus.LLM.backend_names())
  end
end
