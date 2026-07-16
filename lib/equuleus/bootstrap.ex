defmodule Equuleus.Bootstrap do
  @moduledoc """
  Reads (or lazily creates) the JSON file holding settings needed before
  `Equuleus.Repo` can start: the SQLite database path and the secret for
  signing local session cookies.

  Everything else lives in the database itself — this file only breaks the
  chicken-and-egg of "the database path can't live in the database".

  On first run this generates a fresh `secret_key_base`, points
  `database_path` at `Equuleus.Paths.default_database_path/0`, and writes
  the file with mode `0600` (data dir `0700`). Only for `:dev`/`:prod` —
  `:test` keeps its fixed DB + sandbox in `config/test.exs`.

  A missing file is created. A present but malformed file fails loudly
  (with a `.corrupt.<timestamp>` backup) instead of silently regenerating —
  regenerating would orphan Vault-encrypted secrets and invalidate sessions.
  """

  alias Equuleus.Paths

  @type t :: %{database_path: Path.t(), secret_key_base: String.t()}

  @doc """
  Loads the bootstrap file, creating it with fresh defaults if it's missing.

  If the file exists but is unreadable, invalid JSON, or missing required
  keys, raises after copying the bad file to a `.corrupt.<timestamp>`
  sibling — silent regeneration would orphan encrypted secrets.

  Returns a map with `:database_path` and `:secret_key_base` keys.
  """
  @spec load_or_create() :: t()
  def load_or_create do
    path = Paths.bootstrap_path()

    case read(path) do
      {:ok, bootstrap} ->
        secure_permissions!(path)
        bootstrap

      :absent ->
        create(path)

      {:error, reason} ->
        raise_malformed!(path, reason)
    end
  end

  @doc """
  Updates the persisted `database_path` while preserving the existing
  `secret_key_base` (generating one if the file didn't exist yet), then
  writes the file back. Returns the updated bootstrap map.

  Used by the database-switch flow so the next boot opens the chosen
  database. Same `:dev`/`:prod` only constraint as the rest of this module.
  """
  @spec put_database_path(Path.t()) :: t()
  def put_database_path(database_path) when is_binary(database_path) do
    bootstrap = %{load_or_create() | database_path: database_path}
    write(Paths.bootstrap_path(), bootstrap)
    bootstrap
  end

  defp read(path) do
    case File.read(path) do
      {:error, :enoent} ->
        :absent

      {:error, reason} ->
        {:error, {:read_failed, reason}}

      {:ok, contents} ->
        decode(contents)
    end
  end

  defp decode(contents) do
    case Jason.decode(contents) do
      {:ok, %{"database_path" => database_path, "secret_key_base" => secret_key_base}}
      when is_binary(database_path) and is_binary(secret_key_base) ->
        {:ok, %{database_path: database_path, secret_key_base: secret_key_base}}

      {:ok, _} ->
        {:error, :missing_keys}

      {:error, decode_error} ->
        {:error, {:invalid_json, decode_error}}
    end
  end

  defp create(path) do
    bootstrap = %{
      database_path: Paths.default_database_path(),
      secret_key_base: :crypto.strong_rand_bytes(64) |> Base.encode64()
    }

    write(path, bootstrap)
  end

  defp write(path, bootstrap) do
    json =
      %{
        "database_path" => bootstrap.database_path,
        "secret_key_base" => bootstrap.secret_key_base
      }
      |> Jason.encode!(pretty: true)

    File.mkdir_p!(Path.dirname(path))
    File.write!(path, json)
    secure_permissions!(path)

    bootstrap
  end

  # bootstrap.json holds secret_key_base (Vault AES key is derived from it).
  # Restrictive modes matter on multi-user Unix; Windows uses ACLs and
  # File.chmod may no-op or error — ignore failures there.
  defp secure_permissions!(path) do
    _ = File.chmod(Path.dirname(path), 0o700)
    _ = File.chmod(path, 0o600)
    :ok
  end

  defp raise_malformed!(path, reason) do
    backup_path = backup_malformed!(path)

    raise """
    Bootstrap file at #{path} exists but is malformed (#{inspect(reason)}). \
    Regenerating it would orphan encrypted secrets and invalidate sessions. \
    A copy was saved to #{backup_path}. Fix or restore the file, then restart.
    """
  end

  defp backup_malformed!(path) do
    backup_path = "#{path}.corrupt.#{System.system_time(:second)}"
    File.copy!(path, backup_path)
    backup_path
  end
end
