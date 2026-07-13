defmodule Equuleus.Chat.PromptPreset do
  @moduledoc """
  A reusable system prompt / scenario: `name` + optional `description` for
  a picker UI, `content` is the actual prompt text. At most one preset has
  `is_default: true` at a time (enforced by a partial unique index and by
  `Equuleus.Chat.set_default_prompt_preset/1`) — that's the one
  `Equuleus.Chat.Agent` falls back to when a conversation has no
  `system_prompt_override` of its own.
  """
  use Ecto.Schema
  import Ecto.Changeset

  schema "prompt_presets" do
    field :name, :string
    field :description, :string
    field :content, :string
    field :is_default, :boolean, default: false

    timestamps()
  end

  @doc false
  def changeset(prompt_preset, attrs) do
    prompt_preset
    |> cast(attrs, [:name, :description, :content, :is_default])
    |> validate_required([:name, :content])
  end
end
