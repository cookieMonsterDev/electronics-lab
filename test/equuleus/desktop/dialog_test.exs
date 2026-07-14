defmodule Equuleus.Desktop.DialogTest do
  use ExUnit.Case, async: true

  alias Equuleus.Config
  alias Equuleus.Desktop.Dialog

  setup do
    # `:test` always resolves `ui_mode` to `:web` (config/runtime.exs) — no
    # override exists to flip it, and that's the whole point: these tests
    # prove the "outside desktop mode" contract, which is the only path CI
    # ever exercises.
    assert Config.ui_mode() == :web
    refute Config.desktop?()
    :ok
  end

  describe "open_file/1" do
    test "returns {:error, :unsupported} outside desktop mode, without touching :wx" do
      assert Dialog.open_file() == {:error, :unsupported}
    end

    test "returns {:error, :unsupported} regardless of options passed" do
      assert Dialog.open_file(
               title: "Open existing database…",
               default_path: "/tmp/whatever.db",
               extensions: [{"SQLite database", "*.db"}]
             ) == {:error, :unsupported}
    end
  end

  describe "save_file/1" do
    test "returns {:error, :unsupported} outside desktop mode" do
      assert Dialog.save_file() == {:error, :unsupported}
    end

    test "returns {:error, :unsupported} regardless of options passed" do
      assert Dialog.save_file(
               title: "Create new database…",
               default_path: "/tmp/new.db",
               extensions: [{"SQLite database", "*.db"}]
             ) == {:error, :unsupported}
    end
  end

  describe "open_directory/1" do
    test "returns {:error, :unsupported} outside desktop mode" do
      assert Dialog.open_directory() == {:error, :unsupported}
    end

    test "returns {:error, :unsupported} regardless of options passed" do
      assert Dialog.open_directory(title: "Choose materials folder", default_path: "/tmp") ==
               {:error, :unsupported}
    end
  end

  test "none of the three functions crash when called back-to-back" do
    assert Dialog.open_file() == {:error, :unsupported}
    assert Dialog.save_file() == {:error, :unsupported}
    assert Dialog.open_directory() == {:error, :unsupported}
  end
end
