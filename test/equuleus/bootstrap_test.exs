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
      case original do
        nil -> File.rm(path)
        contents -> File.write!(path, contents)
      end
    end)

    File.rm(path)

    :ok
  end

  test "creates a bootstrap file with the default database path and a fresh secret when missing" do
    refute File.exists?(Paths.bootstrap_path())

    bootstrap = Bootstrap.load_or_create()

    assert bootstrap.database_path == Paths.default_database_path()
    assert is_binary(bootstrap.secret_key_base)
    assert byte_size(bootstrap.secret_key_base) > 0
    assert File.exists?(Paths.bootstrap_path())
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
  end

  test "regenerates the file when its contents are missing/malformed" do
    path = Paths.bootstrap_path()
    File.write!(path, "not json")

    bootstrap = Bootstrap.load_or_create()

    assert bootstrap.database_path == Paths.default_database_path()
    assert {:ok, %{}} = path |> File.read!() |> Jason.decode()
  end
end
