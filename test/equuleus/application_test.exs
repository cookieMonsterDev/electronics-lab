defmodule Equuleus.ApplicationTest do
  use ExUnit.Case, async: true

  # Regression guard for docs/improvement-plan.md Phase 2.2: `:test` must
  # always resolve `ui_mode` to `:web`, with no override, and the running
  # supervision tree must therefore never contain a `Desktop.Window` child
  # — CI runners have no display and `mix test` must never touch `:wx`.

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
