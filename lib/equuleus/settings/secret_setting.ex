defmodule Equuleus.Settings.SecretSetting do
  @moduledoc """
  Encrypted-at-rest counterpart of `Equuleus.Settings.Setting`, backing
  `Equuleus.Settings.get_secret/2` and `put_secret/2`.

  ## Storage design

  The `settings` table is a single generic key/value store (one `key`
  unique index, one `value` column) shared by both plain and secret
  settings — simpler than a bespoke per-provider schema. Since an `Ecto`
  field's type is fixed per *schema*, not per *row*, a single schema can't
  have some rows store plaintext and others ciphertext in the same
  `value` column. Two schemas over the same table solve this cleanly:
  `Equuleus.Settings.Setting` types `value` as a plain `:string`, while
  this schema types it as `Equuleus.Settings.Encrypted` (`cloak_ecto`,
  AES-256-GCM via `Equuleus.Vault`), which encrypts on write and decrypts
  on read transparently.

  The tradeoff: both schemas share one `key` keyspace, so a `key` written
  via `Equuleus.Settings.put/2` must not also be written via `put_secret/2`
  (or vice versa) — whichever wrote last wins, and reading it back through
  the *other* schema would try to decrypt plaintext (or treat ciphertext as
  plaintext JSON), which fails. This is an acceptable constraint: callers
  pick one or the other per setting key, same as they'd pick a column in a
  bespoke schema.
  """

  use Ecto.Schema
  import Ecto.Changeset

  schema "settings" do
    field :key, :string
    field :value, Equuleus.Settings.Encrypted

    timestamps()
  end

  @doc false
  def changeset(secret_setting, attrs) do
    secret_setting
    |> cast(attrs, [:key, :value])
    |> validate_required([:key, :value])
    |> unique_constraint(:key)
  end
end
