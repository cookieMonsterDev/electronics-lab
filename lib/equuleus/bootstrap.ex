defmodule Equuleus.Bootstrap do
  @moduledoc """
  Reads (or lazily creates) the tiny JSON file that holds the handful of
  settings needed *before* `Equuleus.Repo` can start: where the SQLite
  database file lives, and the secret used to sign/encrypt local session
  cookies.

  Everything else configurable eventually lives in the database itself
  (`docs/improvement-plan.md`, Phase 3) — this file only exists to break the
  chicken-and-egg problem of "the database path can't live in the
  database".

  On first run (no bootstrap file yet, or an unreadable one) this generates
  a fresh `secret_key_base`, points `database_path` at
  `Equuleus.Paths.default_database_path/0`, and writes the file so
  subsequent boots reuse the same values.

  This module must only be used in `:dev` and `:prod` — the `:test`
  environment keeps its existing fixed `equuleus_test.db` +
  `Ecto.Adapters.SQL.Sandbox` setup in `config/test.exs` untouched, and never
  touches the filesystem locations this module reads/writes.
  """

  alias Equuleus.Paths

  @type t :: %{database_path: Path.t(), secret_key_base: String.t()}

  @doc """
  Loads the bootstrap file, creating it with fresh defaults if it's missing
  or unreadable/malformed.

  Returns a map with `:database_path` and `:secret_key_base` keys.
  """
  @spec load_or_create() :: t()
  def load_or_create do
    path = Paths.bootstrap_path()

    case read(path) do
      {:ok, bootstrap} -> bootstrap
      :error -> create(path)
    end
  end

  @doc """
  Updates the persisted `database_path` while preserving the existing
  `secret_key_base` (generating one if the file didn't exist yet), then
  writes the file back. Returns the updated bootstrap map.

  Used by the "switch database file" flow (`docs/improvement-plan.md`,
  Phase 4.2) so the next boot opens the chosen database. Same `:dev`/`:prod`
  only constraint as the rest of this module — never called under `:test`.
  """
  @spec put_database_path(Path.t()) :: t()
  def put_database_path(database_path) when is_binary(database_path) do
    bootstrap = %{load_or_create() | database_path: database_path}
    write(Paths.bootstrap_path(), bootstrap)
    bootstrap
  end

  defp read(path) do
    with {:ok, contents} <- File.read(path),
         {:ok, %{"database_path" => database_path, "secret_key_base" => secret_key_base}}
         when is_binary(database_path) and is_binary(secret_key_base) <- Jason.decode(contents) do
      {:ok, %{database_path: database_path, secret_key_base: secret_key_base}}
    else
      _ -> :error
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

    File.write!(path, json)

    bootstrap
  end
end
