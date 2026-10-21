defmodule Equuleus.Database do
  @moduledoc """
  Choosing, validating, and switching the active SQLite database file.

  Two halves:

    * **Pure validation** (`validate_candidate/1`) — pre-flight checks on a
      candidate file via a short-lived read-only `Exqlite` connection,
      leaving the running `Equuleus.Repo` alone.

    * **Switch mechanics** (`switch_to/1`, `create_new/1`,
      `restart_persistence/0`) — rebind `Equuleus.Repo`'s `:database`,
      restart `Equuleus.Persistence` so everything comes back up on the new
      file without relaunching the app, and only then persist the new path to
      the bootstrap file. Broadcasts `{:database_switched, path}` on topic
      `"database"`.

  ## Validation pipeline

  `validate_candidate/1` runs, stopping at the first failure:

    1. **Magic header** — first 16 bytes must be `"SQLite format 3\\0"`.
    2. **`PRAGMA integrity_check`** — must return `"ok"`.
    3. **Schema fingerprint** — every table in `expected_tables/0` must exist.
    4. **Pending migrations** — not a rejection; returned so the caller can
       warn and backup before `Ecto.Migrator` runs after the switch.

  Returns `{:ok, %{pending_migrations: [integer()]}}` or `{:error, reason}`.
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
  Human-readable explanation of a `validate_candidate/1` error atom/tuple,
  for flash messages in Settings / onboarding.
  """
  @spec describe_error(term()) :: String.t()
  def describe_error(:not_sqlite), do: "it isn't a SQLite database file"
  def describe_error(:unreadable), do: "the file couldn't be read"
  def describe_error(:integrity_check_failed), do: "it failed SQLite's integrity check"
  def describe_error({:cannot_open, _reason}), do: "SQLite couldn't open it"

  def describe_error(:current_database),
    do: "it's the database currently in use (pick a different file name)"

  def describe_error({:missing_tables, tables}),
    do: "it's missing expected tables (#{Enum.join(tables, ", ")})"

  def describe_error(other), do: inspect(other)

  @doc """
  Flash copy when `switch_to/1` / `create_new/1` can't bring Persistence up
  on the new file (e.g. a migration failed). The switch is rolled back, so
  the app keeps using the previous database.
  """
  @spec restart_failed_message(Path.t()) :: String.t()
  def restart_failed_message(path) do
    "Couldn't switch to #{Path.basename(path)}: the database failed to start. " <>
      "Still using the previous database."
  end

  @doc """
  Validates `path` and either switches immediately (no pending migrations)
  or returns `{:needs_migration, pending}` so the UI can confirm first.
  """
  @spec open(Path.t()) ::
          :ok
          | {:needs_migration, [integer()]}
          | {:error, term()}
  def open(path) do
    case validate_candidate(path) do
      {:ok, %{pending_migrations: []}} -> switch_to(path)
      {:ok, %{pending_migrations: pending}} -> {:needs_migration, pending}
      {:error, _reason} = error -> error
    end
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
    case Exqlite.Sqlite3.prepare(conn, sql) do
      {:ok, stmt} ->
        try do
          Exqlite.Sqlite3.fetch_all(conn, stmt)
        after
          Exqlite.Sqlite3.release(conn, stmt)
        end

      {:error, _reason} = error ->
        error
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
  its schema. Any existing file at `path` (and its stale `-wal`/`-shm`
  siblings) is truncated first so "create new" always starts clean. Refuses
  with `{:error, :current_database}` when `path` is the database currently
  in use, which truncating would destroy. See `switch_to/1` for the switch
  mechanics.
  """
  @spec create_new(Path.t()) :: :ok | {:error, term()}
  def create_new(path) do
    with :ok <- refuse_current_database(path),
         :ok <- File.mkdir_p(Path.dirname(path)),
         :ok <- File.write(path, ""),
         :ok <- remove_wal_siblings(path) do
      switch_to(path)
    end
  end

  defp refuse_current_database(path) do
    current = current_path()

    if current && Path.expand(path) == Path.expand(current),
      do: {:error, :current_database},
      else: :ok
  end

  defp remove_wal_siblings(path) do
    Enum.reduce_while(["-wal", "-shm"], :ok, fn suffix, :ok ->
      case File.rm(path <> suffix) do
        result when result in [:ok, {:error, :enoent}] -> {:cont, :ok}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
  end

  @doc """
  Switches the running app to the database at `path`:

    1. cancels in-flight chat agent runs (they live outside the Persistence
       subtree and would otherwise keep writing into the newly opened file);
    2. rebinds `Equuleus.Repo`'s configured `:database` in the application
       environment (so the restart below binds to the new file);
    3. restarts the `Equuleus.Persistence` subtree (`restart_persistence/0`),
       whose `Ecto.Migrator` child migrates the file;
    4. only once that succeeded, persists the new path to the bootstrap file
       (so the next boot uses it) — see `Equuleus.Bootstrap.put_database_path/1`;
    5. clears `Equuleus.Settings`' cache, so cached reads from the previous
       database aren't served against the new one;
    6. broadcasts `{:database_switched, path}` on the `"database"` topic.

  Returns `:ok`, or `{:error, {:restart_failed, reason}}` if the subtree
  didn't come up on the new file (e.g. a migration raised). On that error
  the previous `:database` is restored and Persistence restarted on it, and
  the bootstrap file is left untouched, so neither this session nor the next
  launch is stranded on the broken file.
  """
  @spec switch_to(Path.t()) :: :ok | {:error, {:restart_failed, term()}}
  def switch_to(path) do
    Equuleus.Chat.cancel_all_agent_runs()
    previous = current_path()
    put_repo_database(path)

    case restart_persistence() do
      {:ok, _pid} ->
        Bootstrap.put_database_path(path)
        Equuleus.Settings.clear_cache()
        broadcast_switched(path)
        :ok

      {:error, reason} ->
        Logger.error("Equuleus.Persistence restart failed after DB switch: #{inspect(reason)}")
        restore_previous_database(previous)
        {:error, {:restart_failed, reason}}
    end
  end

  defp restore_previous_database(previous) do
    put_repo_database(previous)

    case restart_persistence() do
      {:ok, _pid} ->
        Equuleus.Settings.clear_cache()

      {:error, reason} ->
        Logger.error(
          "Equuleus.Persistence restart failed restoring #{inspect(previous)}: #{inspect(reason)}"
        )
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
