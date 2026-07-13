defmodule Equuleus.Repo.Migrations.CreateSettings do
  use Ecto.Migration

  def change do
    create table(:settings) do
      # `:binary` (BLOB affinity in SQLite) rather than `:text`, so the same
      # column can hold both plaintext JSON (for `Equuleus.Settings.Setting`)
      # and opaque encrypted bytes (for `Equuleus.Settings.SecretSetting`,
      # via `Equuleus.Settings.Encrypted`/Cloak) without SQLite's TEXT-affinity
      # coercion mangling ciphertext that isn't valid UTF-8. BLOB affinity
      # never attempts to convert a value's storage class, so plain JSON text
      # round-trips exactly the same as always.
      add :key, :string, null: false
      add :value, :binary

      timestamps()
    end

    create unique_index(:settings, [:key])
  end
end
