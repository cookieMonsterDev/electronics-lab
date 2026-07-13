defmodule Equuleus.PathsTest do
  use ExUnit.Case, async: true

  alias Equuleus.Paths

  describe "data_dir/0" do
    test "returns an existing, absolute directory named after the app" do
      dir = Paths.data_dir()

      assert is_binary(dir)
      assert Path.type(dir) == :absolute
      assert Path.basename(dir) == "Equuleus"
      assert File.dir?(dir)
    end

    test "is idempotent" do
      assert Paths.data_dir() == Paths.data_dir()
    end
  end

  describe "default_database_path/0" do
    test "is equuleus.db under the data dir" do
      assert Paths.default_database_path() == Path.join(Paths.data_dir(), "equuleus.db")
    end
  end

  describe "default_materials_dir/0" do
    test "is an existing materials directory under the data dir" do
      dir = Paths.default_materials_dir()

      assert dir == Path.join(Paths.data_dir(), "materials")
      assert File.dir?(dir)
    end
  end

  describe "bootstrap_path/0" do
    test "is bootstrap.json under the data dir" do
      assert Paths.bootstrap_path() == Path.join(Paths.data_dir(), "bootstrap.json")
    end
  end
end
