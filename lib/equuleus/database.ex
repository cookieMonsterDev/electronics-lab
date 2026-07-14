defmodule Equuleus.Database do
  @moduledoc """
  Choosing, validating, and switching the active SQLite database file
  (`docs/improvement-plan.md`, Phase 4.2).

  Two halves:

    * **Pure validation** (`validate_candidate/1`) — pre-flight checks run
      against a candidate file *directly*, via a short-lived read-only
      `Exqlite` connection, so the currently-running `Equuleus.Repo` is
      never disturbed. This is pure logic and fully unit-testable without
      any desktop/GUI involvement.

    * **Switch mechanics** (`switch_to/1`, `create_new/1`,
      `restart_persistence/0`) — persist the new path to the bootstrap file,
      rebind `Equuleus.Repo`'s configured `:database`, and restart the
      `Equuleus.Persistence` subtree (`Repo` → migrator → `Oban` →
      `TickerCache`) so everything comes back up bound to the new file
      without relaunching the app or the endpoint. A `:database_switched`
      PubSub broadcast (topic `"database"`) lets other LiveViews re-fetch.

  ## Validation pipeline

  `validate_candidate/1` runs, in order (stopping at the first failure):

    1. **Magic header** — the first 16 bytes must equal
       `"SQLite format 3\\0"`. Cheap, catches "this isn't a database at all"
       before touching `Exqlite`.
    2. **`PRAGMA integrity_check`** — must return the single row `"ok"`.
    3. **Schema fingerprint** — every table in `expected_tables/0` must
       exist in `sqlite_master` (so we don't switch onto some unrelated
       SQLite file that happens to be intact).
    4. **Pending migrations** — the file's `schema_migrations` rows are
       compared against this build's known migration versions. Pending
       migrations are *not* a rejection: they're returned so the caller can
       warn, back the file up (`backup_for_migration/1`), and let the
       normal `Ecto.Migrator` child migrate it after the switch.

  Returns `{:ok, %{pending_migrations: [integer()]}}` on success (the list
  is empty for an already-up-to-date file), or `{:error, reason}` for a
  hard rejection.
  """

  require Logger

  alias Equuleus.Bootstrap

  @pubsub Equuleus.PubSub
  @topic "database"

  # First 16 bytes of every SQLite 3 database file (including the trailing
  # NUL). See https://www.sqlite.org/fileformat.html#the_database_header.
  @sqlite_magic "SQLite format 3\0"

  # A representative slice of the app's schema — `schema_migrations` and
  # `settings` plus a few core app tables. If any is missing, the file
  # isn't an Equuleus database (or is from before these existed) and we
  # refuse to switch onto it. Deliberately not the full table list: the
  # point is a fingerprint, not a migration-by-migration equivalence check
  # (that's what the pending-migrations step is for).
  @expected_tables ~w(schema_migrations settings companies conversations chunks)

  @type validation ::
          {:ok, %{pending_migrations: [integer()]}}
          | {:error,
             :unreadable
             | :not_sqlite
             | :integrity_check_failed
             | {:cannot_open, term()}
             | {:missing_tables, [String.t()]}}

  @doc "The path of the SQLite file `Equuleus.Repo` is currently bound to."
  @spec current_path() :: Path.t() | nil
  def current_path do
    :equuleus
    |> Application.get_env(Equuleus.Repo, [])
    |> Keyword.get(:database)
  end

  @doc """
  Validates a candidate database file without touching the running `Repo`.
  See the moduledoc for the full pipeline and return shape.
  """
  @spec validate_candidate(Path.t()) :: validation()
  def validate_candidate(path) do
    with :ok <- check_magic_header(path),
         {:ok, conn} <- open_readonly(path) do
      try do
        with :ok <- check_integrity(conn),
             :ok <- check_schema(conn) do
          {:ok, %{pending_migrations: pending_migrations(conn)}}
        end
      after
        Exqlite.Sqlite3.close(conn)
      end
    end
  end

  defp check_magic_header(path) do
    case File.open(path, [:read, :binary], fn io -> IO.binread(io, 16) end) do
      {:ok, @sqlite_magic} -> :ok
      {:ok, _other} -> {:error, :not_sqlite}
      {:error, _reason} -> {:error, :unreadable}
    end
  end

  defp open_readonly(path) do
    case Exqlite.Sqlite3.open(path, mode: [:readonly]) do
      {:ok, conn} -> {:ok, conn}
      {:error, reason} -> {:error, {:cannot_open, reason}}
    end
  end

  defp check_integrity(conn) do
    case query(conn, "PRAGMA integrity_check") do
      {:ok, [["ok"]]} -> :ok
      _ -> {:error, :integrity_check_failed}
    end
  end

  defp check_schema(conn) do
    case query(conn, "SELECT name FROM sqlite_master WHERE type = 'table'") do
      {:ok, rows} ->
        present = MapSet.new(List.flatten(rows))

        case Enum.reject(@expected_tables, &MapSet.member?(present, &1)) do
          [] -> :ok
          missing -> {:error, {:missing_tables, missing}}
        end

      {:error, _reason} ->
        {:error, :integrity_check_failed}
    end
  end

  @doc """
  The migration versions present in this build that the candidate database
  (already opened `conn`) has *not* recorded in its `schema_migrations`
  table, sorted ascending. Empty when the file is up to date.
  """
  @spec pending_migrations(reference()) :: [integer()]
  def pending_migrations(conn) do
    applied =
      case query(conn, "SELECT version FROM schema_migrations") do
        {:ok, rows} -> rows |> List.flatten() |> MapSet.new()
        {:error, _} -> MapSet.new()
      end

    known_migration_versions()
    |> Enum.reject(&MapSet.member?(applied, &1))
    |> Enum.sort()
  end

  @doc """
  Every migration version known to this build, read from the repo's
  migrations directory (the leading integer of each `*.exs` filename).
  Uses the on-disk migration files rather than the running repo's applied
  set so it reflects what the code *would* migrate a candidate file up to.
  """
  @spec known_migration_versions() :: [integer()]
  def known_migration_versions do
    Equuleus.Repo
    |> Ecto.Migrator.migrations_path()
    |> File.ls!()
    |> Enum.flat_map(fn file ->
      case Integer.parse(Path.basename(file)) do
        {version, "_" <> _rest} -> [version]
        _ -> []
      end
    end)
    |> Enum.sort()
  end

  defp query(conn, sql) do
    with {:ok, stmt} <- Exqlite.Sqlite3.prepare(conn, sql),
         {:ok, rows} <- Exqlite.Sqlite3.fetch_all(conn, stmt) do
      Exqlite.Sqlite3.release(conn, stmt)
      {:ok, rows}
    end
  end

  @doc """
  Copies `path` aside to a timestamped `<name>.pre-migration-backup-<ts>.db`
  next to it, returning `{:ok, backup_path}`. Called before switching onto a
  database that has pending migrations, so the pre-upgrade file is preserved
  if a migration ever goes wrong.
  """
  @spec backup_for_migration(Path.t()) :: {:ok, Path.t()} | {:error, term()}
  def backup_for_migration(path) do
    timestamp = DateTime.utc_now() |> Calendar.strftime("%Y%m%d%H%M%S")
    dir = Path.dirname(path)
    base = Path.basename(path, Path.extname(path))
    backup = Path.join(dir, "#{base}.pre-migration-backup-#{timestamp}.db")

    case File.cp(path, backup) do
      :ok -> {:ok, backup}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Points the app at a freshly created database file: the file is (re)created
  empty and the app switches to it, letting the normal migration path build
  its schema. Any existing file at `path` is truncated first so "create new"
  always starts clean. See `switch_to/1` for the switch mechanics.
  """
  @spec create_new(Path.t()) :: :ok | {:error, term()}
  def create_new(path) do
    with :ok <- File.mkdir_p(Path.dirname(path)),
         :ok <- File.write(path, "") do
      switch_to(path)
    end
  end

  @doc """
  Switches the running app to the database at `path`:

    1. persists the new path to the bootstrap file (so the next boot uses
       it) — see `Equuleus.Bootstrap.put_database_path/1`;
    2. rebinds `Equuleus.Repo`'s configured `:database` in the application
       environment (so the restart below binds to the new file);
    3. restarts the `Equuleus.Persistence` subtree (`restart_persistence/0`);
    4. broadcasts `{:database_switched, path}` on the `"database"` topic.

  Returns `:ok`, or `{:error, {:restart_failed, reason}}` if the subtree
  didn't come back up (the plan's Plan B — prompt the user to relaunch — is
  the caller's responsibility on that error, since the bootstrap file
  already points at the new path).
  """
  @spec switch_to(Path.t()) :: :ok | {:error, {:restart_failed, term()}}
  def switch_to(path) do
    Bootstrap.put_database_path(path)
    put_repo_database(path)

    case restart_persistence() do
      {:ok, _pid} ->
        broadcast_switched(path)
        :ok

      {:error, reason} ->
        Logger.error("Equuleus.Persistence restart failed after DB switch: #{inspect(reason)}")
        {:error, {:restart_failed, reason}}
    end
  end

  defp put_repo_database(path) do
    config = Application.get_env(:equuleus, Equuleus.Repo, [])
    Application.put_env(:equuleus, Equuleus.Repo, Keyword.put(config, :database, path))
  end

  @doc """
  Terminates and restarts the `Equuleus.Persistence` child of the top-level
  application supervisor, so `Repo`/`Oban`/`TickerCache` come back up bound
  to whatever `Equuleus.Repo`'s configured `:database` currently is. The
  `Ecto.Migrator` child inside `Equuleus.Persistence` re-runs on start,
  migrating the (possibly freshly created or newly opened) file.

  Exposed on its own so it can be unit-tested directly against a temp
  database, independent of the full Settings/LiveView flow.
  """
  @spec restart_persistence() :: {:ok, pid()} | {:error, term()}
  def restart_persistence do
    supervisor = Equuleus.Supervisor
    child = Equuleus.Persistence

    _ = Supervisor.terminate_child(supervisor, child)

    case Supervisor.restart_child(supervisor, child) do
      {:ok, pid} -> {:ok, pid}
      {:ok, pid, _info} -> {:ok, pid}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Subscribes the calling process to database-switch events. Handle
  `{:database_switched, path}` in a `handle_info/2` to re-fetch data after
  the active database changes.
  """
  @spec subscribe() :: :ok | {:error, term()}
  def subscribe, do: Phoenix.PubSub.subscribe(@pubsub, @topic)

  defp broadcast_switched(path) do
    Phoenix.PubSub.broadcast(@pubsub, @topic, {:database_switched, path})
  end

  @doc """
  Reveals `path` in the OS file manager (Finder / Explorer / the default
  file manager), selecting the file where the platform supports it. Only
  acts in `:desktop` ui_mode; a no-op returning `{:error, :unsupported}`
  otherwise (e.g. `:web`/`:test`, where there's no desktop session to open
  a window in).
  """
  @spec reveal_in_file_manager(Path.t()) :: :ok | {:error, term()}
  def reveal_in_file_manager(path) do
    if Equuleus.Config.desktop?() do
      do_reveal(:os.type(), path)
    else
      {:error, :unsupported}
    end
  end

  defp do_reveal({:unix, :darwin}, path), do: run_reveal("open", ["-R", path])
  defp do_reveal({:win32, _}, path), do: run_reveal("explorer", ["/select,#{path}"])
  defp do_reveal({:unix, _}, path), do: run_reveal("xdg-open", [Path.dirname(path)])
  defp do_reveal(_other, _path), do: {:error, :unsupported}

  defp run_reveal(cmd, args) do
    case System.find_executable(cmd) do
      nil ->
        {:error, {:executable_not_found, cmd}}

      _found ->
        # Some file managers (notably Windows Explorer) exit non-zero even
        # on success, so the exit status isn't a reliable signal here —
        # launching the command at all is the whole job.
        _ = System.cmd(cmd, args, stderr_to_stdout: true)
        :ok
    end
  rescue
    e -> {:error, e}
  end
end
