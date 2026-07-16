defmodule Equuleus.BootstrapTest do
  use ExUnit.Case, async: false

  alias Equuleus.Bootstrap
  alias Equuleus.Paths

  # These tests touch the real OS user-data directory (there's no override
  # hook for it — see Equuleus.Paths), so each test carefully backs up and
  # restores whatever bootstrap file already exists there to avoid leaving
  # side effects on the machine running the suite.
  setup do
    path = Paths.bootstrap_path()
    original = if File.exists?(path), do: File.read!(path)

    on_exit(fn ->
      for corrupt <- Path.wildcard(path <> ".corrupt.*"), do: File.rm(corrupt)

      case original do
        nil ->
          File.rm(path)

        contents ->
          File.write!(path, contents)
          _ = File.chmod(path, 0o600)
      end
    end)

    File.rm(path)
    for corrupt <- Path.wildcard(path <> ".corrupt.*"), do: File.rm(corrupt)

    :ok
  end

  test "creates a bootstrap file with the default database path and a fresh secret when missing" do
    refute File.exists?(Paths.bootstrap_path())

    bootstrap = Bootstrap.load_or_create()

    assert bootstrap.database_path == Paths.default_database_path()
    assert is_binary(bootstrap.secret_key_base)
    assert byte_size(bootstrap.secret_key_base) > 0
    assert File.exists?(Paths.bootstrap_path())
    assert_owner_only_permissions!(Paths.bootstrap_path())
    assert_owner_only_dir!(Paths.data_dir())
  end

  test "reuses an existing bootstrap file's values instead of regenerating them" do
    path = Paths.bootstrap_path()

    File.write!(
      path,
      Jason.encode!(%{"database_path" => "/tmp/custom.db", "secret_key_base" => "abc123"})
    )

    assert Bootstrap.load_or_create() == %{
             database_path: "/tmp/custom.db",
             secret_key_base: "abc123"
           }

    assert_owner_only_permissions!(path)
  end

  test "raises and backs up when the file exists but is malformed JSON" do
    path = Paths.bootstrap_path()
    File.write!(path, "not json")

    assert_raise RuntimeError, ~r/malformed/, fn ->
      Bootstrap.load_or_create()
    end

    assert File.exists?(path)
    assert File.read!(path) == "not json"
    assert [_backup] = Path.wildcard(path <> ".corrupt.*")
  end

  test "raises and backs up when required keys are missing" do
    path = Paths.bootstrap_path()
    File.write!(path, Jason.encode!(%{"database_path" => "/tmp/only-path.db"}))

    assert_raise RuntimeError, ~r/malformed/, fn ->
      Bootstrap.load_or_create()
    end

    assert File.exists?(path)
    assert [_backup] = Path.wildcard(path <> ".corrupt.*")
  end

  describe "put_database_path/1" do
    test "updates database_path while preserving the existing secret_key_base" do
      path = Paths.bootstrap_path()

      File.write!(
        path,
        Jason.encode!(%{"database_path" => "/tmp/old.db", "secret_key_base" => "keep-me-secret"})
      )

      updated = Bootstrap.put_database_path("/tmp/new.db")

      assert updated == %{database_path: "/tmp/new.db", secret_key_base: "keep-me-secret"}
      assert_owner_only_permissions!(path)

      # Round-trips through the file, so the next boot reads the new path.
      assert Bootstrap.load_or_create() == %{
               database_path: "/tmp/new.db",
               secret_key_base: "keep-me-secret"
             }
    end

    test "creates the file with a fresh secret when none exists yet" do
      refute File.exists?(Paths.bootstrap_path())

      updated = Bootstrap.put_database_path("/tmp/fresh.db")

      assert updated.database_path == "/tmp/fresh.db"
      assert is_binary(updated.secret_key_base) and byte_size(updated.secret_key_base) > 0
      assert File.exists?(Paths.bootstrap_path())
      assert_owner_only_permissions!(Paths.bootstrap_path())
    end
  end

  defp assert_owner_only_permissions!(path) do
    {:ok, %{mode: mode}} = File.stat(path)
    assert Bitwise.band(mode, 0o777) == 0o600
  end

  defp assert_owner_only_dir!(path) do
    {:ok, %{mode: mode}} = File.stat(path)
    assert Bitwise.band(mode, 0o777) == 0o700
  end
end
