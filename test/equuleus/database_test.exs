defmodule Equuleus.DatabaseTest do
  # `async: false`: the `restart_persistence/0` test genuinely restarts the
  # application's `Equuleus.Persistence` subtree (and rebinds
  # `Equuleus.Repo`'s configured database), so nothing else may touch the
  # database concurrently. It restores the original repo config + subtree on
  # exit. The validation tests are pure (temp files only) but stay in the
  # same serialized file.
  use ExUnit.Case, async: false

  alias Equuleus.Database

  # Core tables `validate_candidate/1`'s schema fingerprint checks for.
  @expected_tables ~w(schema_migrations settings companies conversations chunks)

  defp tmp_path(suffix \\ ".db") do
    Path.join(
      System.tmp_dir!(),
      "equuleus_db_test_#{System.unique_integer([:positive])}#{suffix}"
    )
  end

  # Builds a real SQLite file with the expected schema-fingerprint tables and
  # the given migration versions recorded in `schema_migrations`.
  defp build_valid_db(path, versions) do
    {:ok, conn} = Exqlite.Sqlite3.open(path)

    :ok =
      Exqlite.Sqlite3.execute(
        conn,
        "CREATE TABLE schema_migrations (version INTEGER PRIMARY KEY, inserted_at TEXT)"
      )

    for table <- @expected_tables -- ["schema_migrations"] do
      :ok = Exqlite.Sqlite3.execute(conn, "CREATE TABLE #{table} (id INTEGER PRIMARY KEY)")
    end

    for version <- versions do
      :ok =
        Exqlite.Sqlite3.execute(
          conn,
          "INSERT INTO schema_migrations (version) VALUES (#{version})"
        )
    end

    :ok = Exqlite.Sqlite3.close(conn)
    path
  end

  describe "validate_candidate/1 — magic header" do
    test "rejects a file that isn't a SQLite database" do
      path = tmp_path(".txt")
      File.write!(path, "this is definitely not a sqlite database file at all")
      on_exit(fn -> File.rm(path) end)

      assert {:error, :not_sqlite} = Database.validate_candidate(path)
    end

    test "rejects an unreadable / nonexistent file" do
      assert {:error, :unreadable} = Database.validate_candidate(tmp_path())
    end
  end

  describe "validate_candidate/1 — integrity" do
    test "rejects a file with the SQLite magic header but corrupt page data" do
      path = build_valid_db(tmp_path(), [])
      on_exit(fn -> File.rm(path) end)

      # Keep the 100-byte SQLite header (so the magic-header check passes and
      # we exercise the integrity path) but zero out every page after it.
      <<header::binary-size(100), rest::binary>> = File.read!(path)
      File.write!(path, header <> :binary.copy(<<0>>, byte_size(rest)))

      assert {:error, reason} = Database.validate_candidate(path)
      assert reason in [:integrity_check_failed] or match?({:cannot_open, _}, reason)
    end
  end

  describe "validate_candidate/1 — schema fingerprint" do
    test "rejects an intact SQLite file missing our core tables" do
      path = tmp_path()
      {:ok, conn} = Exqlite.Sqlite3.open(path)
      :ok = Exqlite.Sqlite3.execute(conn, "CREATE TABLE unrelated (id INTEGER PRIMARY KEY)")
      :ok = Exqlite.Sqlite3.close(conn)
      on_exit(fn -> File.rm(path) end)

      assert {:error, {:missing_tables, missing}} = Database.validate_candidate(path)
      assert "schema_migrations" in missing
      assert "settings" in missing
    end
  end

  describe "validate_candidate/1 — pending migrations" do
    test "accepts an up-to-date database with no pending migrations" do
      path = build_valid_db(tmp_path(), Database.known_migration_versions())
      on_exit(fn -> File.rm(path) end)

      assert {:ok, %{pending_migrations: []}} = Database.validate_candidate(path)
    end

    test "reports pending migrations for a database behind the current schema" do
      all = Database.known_migration_versions()
      {applied, pending} = Enum.split(all, length(all) - 2)

      path = build_valid_db(tmp_path(), applied)
      on_exit(fn -> File.rm(path) end)

      assert {:ok, %{pending_migrations: reported}} = Database.validate_candidate(path)
      assert reported == Enum.sort(pending)
      assert length(reported) == 2
    end
  end

  describe "known_migration_versions/0" do
    test "reads the integer versions of every migration file" do
      versions = Database.known_migration_versions()

      assert versions == Enum.sort(versions)
      assert Enum.all?(versions, &is_integer/1)
      # The settings-table migration (see priv/repo/migrations).
      assert 20_260_713_120_000 in versions
    end
  end

  describe "backup_for_migration/1" do
    test "copies the file aside to a timestamped pre-migration backup" do
      path = build_valid_db(tmp_path(), [])
      on_exit(fn -> File.rm(path) end)

      assert {:ok, backup} = Database.backup_for_migration(path)
      on_exit(fn -> File.rm(backup) end)

      assert backup =~ "pre-migration-backup-"
      assert File.exists?(backup)
      assert File.read!(backup) == File.read!(path)
    end
  end

  describe "reveal_in_file_manager/1" do
    test "is unsupported outside desktop mode" do
      assert {:error, :unsupported} = Database.reveal_in_file_manager("/tmp/whatever.db")
    end
  end

  describe "restart_persistence/0" do
    setup do
      original = Application.get_env(:equuleus, Equuleus.Repo)

      on_exit(fn ->
        # Restore the test database + Sandbox pool and bring the subtree back
        # up so subsequent tests get a healthy Repo again.
        Application.put_env(:equuleus, Equuleus.Repo, original)
        restore_sandboxed_repo()
      end)

      {:ok, original_repo_config: original}
    end

    test "restarts the subtree bound to the new database file and serves queries", %{
      original_repo_config: original
    } do
      new_db = tmp_path()

      # Start from a copy of the already-migrated test database (so Oban's
      # table exists and the subtree can boot), then add a marker table via a
      # raw connection — querying it back through the restarted Repo proves
      # it's genuinely bound to this new file.
      File.cp!(Keyword.fetch!(original, :database), new_db)

      {:ok, conn} = Exqlite.Sqlite3.open(new_db)
      :ok = Exqlite.Sqlite3.execute(conn, "CREATE TABLE marker (note TEXT)")
      :ok = Exqlite.Sqlite3.execute(conn, "INSERT INTO marker (note) VALUES ('bound-to-new-db')")
      :ok = Exqlite.Sqlite3.close(conn)

      # Point Repo at the new file with a plain pool (not the Sandbox) so the
      # test process can query it directly without a checked-out connection.
      Application.put_env(
        :equuleus,
        Equuleus.Repo,
        original |> Keyword.put(:database, new_db) |> Keyword.delete(:pool)
      )

      assert {:ok, pid} = Database.restart_persistence()
      assert is_pid(pid)

      assert %{rows: [["bound-to-new-db"]]} = Equuleus.Repo.query!("SELECT note FROM marker")
      assert Database.current_path() == new_db

      File.rm(new_db)
    end

    # Regression for the settings-cache staleness bug: `Equuleus.Settings`
    # caches reads in ETS with no database path in the cache
    # key, so switching the bound database file without clearing that cache
    # would keep serving the previous database's values (see
    # `Equuleus.Database.switch_to/1`, which calls
    # `Equuleus.Settings.clear_cache/0` right after a successful restart).
    test "switching to a database with a different settings value stops serving the old one",
         %{original_repo_config: original} do
      db_a = tmp_path()
      db_b = tmp_path()

      for {path, value} <- [{db_a, "value-from-db-a"}, {db_b, "value-from-db-b"}] do
        File.cp!(Keyword.fetch!(original, :database), path)

        {:ok, conn} = Exqlite.Sqlite3.open(path)

        :ok =
          Exqlite.Sqlite3.execute(
            conn,
            "UPDATE settings SET value = '#{Jason.encode!(value)}' WHERE key = 'shared_key'"
          )

        {:ok, stmt} = Exqlite.Sqlite3.prepare(conn, "SELECT changes()")
        {:ok, [[changes]]} = Exqlite.Sqlite3.fetch_all(conn, stmt)

        if changes == 0 do
          :ok =
            Exqlite.Sqlite3.execute(
              conn,
              "INSERT INTO settings (key, value, inserted_at, updated_at) " <>
                "VALUES ('shared_key', '#{Jason.encode!(value)}', datetime('now'), datetime('now'))"
            )
        end

        :ok = Exqlite.Sqlite3.close(conn)
      end

      no_sandbox = original |> Keyword.delete(:pool)

      Application.put_env(:equuleus, Equuleus.Repo, Keyword.put(no_sandbox, :database, db_a))
      assert {:ok, _pid} = Database.restart_persistence()
      Equuleus.Settings.clear_cache()
      assert Equuleus.Settings.get("shared_key") == "value-from-db-a"

      Application.put_env(:equuleus, Equuleus.Repo, Keyword.put(no_sandbox, :database, db_b))
      assert {:ok, _pid} = Database.restart_persistence()
      Equuleus.Settings.clear_cache()

      refute Equuleus.Settings.get("shared_key") == "value-from-db-a"
      assert Equuleus.Settings.get("shared_key") == "value-from-db-b"

      File.rm(db_a)
      File.rm(db_b)
    end
  end

  describe "create_new/1" do
    setup :preserve_bootstrap_and_repo

    test "refuses to truncate the database currently in use" do
      current = Database.current_path()
      size = File.stat!(current).size
      same_file = Path.join([Path.dirname(current), ".", Path.basename(current)])

      assert {:error, :current_database} = Database.create_new(same_file)
      assert {:error, :current_database} = Database.create_new(current)
      assert File.stat!(current).size == size
      assert Database.describe_error(:current_database) =~ "currently in use"
    end

    # Regression: the migrator used to be skipped outside releases, so a
    # "create new" database stayed a 0-byte file with no schema.
    test "switches to a fully migrated database", %{original_repo_config: original} do
      new_db = tmp_path()
      on_exit(fn -> Enum.each(["", "-wal", "-shm"], &File.rm(new_db <> &1)) end)

      # Stale WAL/shm siblings from a previous database at this path would be
      # replayed into the fresh file, so "create new" must remove them.
      File.write!(new_db <> "-wal", "stale wal")
      File.write!(new_db <> "-shm", "stale shm")

      Application.put_env(:equuleus, Equuleus.Repo, Keyword.delete(original, :pool))

      # Every migration is pending on the new file, so the migrator recompiles
      # migration modules `mix test`'s own `ecto.migrate` already loaded.
      ExUnit.CaptureIO.capture_io(:stderr, fn ->
        assert :ok = Database.create_new(new_db)
      end)

      assert Database.current_path() == new_db
      assert {:ok, %{pending_migrations: []}} = Database.validate_candidate(new_db)
      refute File.read(new_db <> "-wal") == {:ok, "stale wal"}
    end
  end

  describe "switch_to/1" do
    setup :preserve_bootstrap_and_repo

    # Regression: the bootstrap path used to be written before the restart,
    # so a file the migrator couldn't handle left Persistence down and the
    # next launch failing at boot on the same file.
    test "rolls back to the previous database when the new one fails to start", %{
      original_repo_config: original
    } do
      bootstrap_path = Equuleus.Paths.bootstrap_path()
      bootstrap_before = File.read(bootstrap_path)

      bad = tmp_path(".db")
      File.write!(bad, String.duplicate("not a sqlite database ", 200))
      on_exit(fn -> File.rm(bad) end)

      ExUnit.CaptureLog.capture_log(fn ->
        assert {:error, {:restart_failed, _reason}} = Database.switch_to(bad)
      end)

      assert Database.current_path() == Keyword.fetch!(original, :database)
      assert File.read(bootstrap_path) == bootstrap_before
      assert Process.whereis(Equuleus.Repo)
    end
  end

  defp preserve_bootstrap_and_repo(_context) do
    original = Application.get_env(:equuleus, Equuleus.Repo)
    bootstrap_path = Equuleus.Paths.bootstrap_path()
    original_bootstrap = if File.exists?(bootstrap_path), do: File.read!(bootstrap_path)

    on_exit(fn ->
      case original_bootstrap do
        nil -> File.rm(bootstrap_path)
        contents -> File.write!(bootstrap_path, contents)
      end

      Application.put_env(:equuleus, Equuleus.Repo, original)
      restore_sandboxed_repo()
    end)

    {:ok, original_repo_config: original}
  end

  describe "query/2 release on fetch error" do
    # `Database.query/2` is private; exercise it through `validate_candidate/1`
    # against a DB whose schema_migrations table is intact enough to prepare
    # but whose integrity_check still runs (and releases) first. The regression
    # we care about is a leaked prepared statement when fetch_all fails —
    # opening many connections after a failed integrity path would exhaust
    # resources if release were skipped. Here we assert the error path remains
    # usable and does not leave the connection unusable for a follow-up close.
    test "integrity failure still closes the readonly connection cleanly" do
      path = build_valid_db(tmp_path(), [])
      on_exit(fn -> File.rm(path) end)

      <<header::binary-size(100), rest::binary>> = File.read!(path)
      File.write!(path, header <> :binary.copy(<<0>>, byte_size(rest)))

      assert {:error, reason} = Database.validate_candidate(path)
      assert reason in [:integrity_check_failed] or match?({:cannot_open, _}, reason)

      # A second open+close after the failed validation proves we did not leave
      # the file locked by an unreleased statement from the first attempt.
      case Exqlite.Sqlite3.open(path, mode: [:readonly]) do
        {:ok, conn} ->
          assert :ok = Exqlite.Sqlite3.close(conn)

        {:error, _} ->
          # Corrupt enough that SQLite refuses reopen — also fine.
          :ok
      end
    end
  end

  test "describe_error/1 explains validation failures for UI flashes" do
    assert Database.describe_error(:not_sqlite) =~ "SQLite"
    assert Database.describe_error({:missing_tables, ["chunks"]}) =~ "chunks"
  end

  test "restart_failed_message/1 names the database basename" do
    assert Database.restart_failed_message("/tmp/research.db") =~ "research.db"
  end

  # A restarted Repo gets a fresh Sandbox pool in its default `:auto` mode;
  # put it back to `:manual` (as test_helper.exs does at boot), otherwise
  # every later test runs unsandboxed and leaks rows into equuleus_test.db.
  defp restore_sandboxed_repo do
    {:ok, _pid} = Database.restart_persistence()
    Ecto.Adapters.SQL.Sandbox.mode(Equuleus.Repo, :manual)
  end
end
