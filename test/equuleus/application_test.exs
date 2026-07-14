defmodule Equuleus.ApplicationTest do
  use ExUnit.Case, async: true

  # `:test` must resolve ui_mode to `:web` with no Desktop.Window child.

  test "ui_mode is forced to :web in the test environment" do
    assert Equuleus.Config.ui_mode() == :web
    refute Equuleus.Config.desktop?()
  end

  test "the running application does not start a Desktop.Window" do
    children = Supervisor.which_children(Equuleus.Supervisor)

    refute Enum.any?(children, fn {_id, _pid, _type, modules} ->
             Desktop.Window in modules
           end)

    assert Process.whereis(EquuleusWindow) == nil
  end
end
