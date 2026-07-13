defmodule Equuleus.Settings.Setting do
  @moduledoc """
  Generic key/value row backing `Equuleus.Settings.get/2` and `put/2`.
  `value` is stored as a JSON-encoded string — see `Equuleus.Settings` for
  the encoding/decoding contract.

  Shares the `settings` table with `Equuleus.Settings.SecretSetting`, which
  maps the same `value` column to an encrypted `Ecto.Type` instead — see
  that module's moduledoc for why a plain key/value setting and a secret
  must not share the same `key`.
  """

  use Ecto.Schema
  import Ecto.Changeset

  schema "settings" do
    field :key, :string
    field :value, :string

    timestamps()
  end

  @doc false
  def changeset(setting, attrs) do
    setting
    |> cast(attrs, [:key, :value])
    |> validate_required([:key, :value])
    |> unique_constraint(:key)
  end
end
