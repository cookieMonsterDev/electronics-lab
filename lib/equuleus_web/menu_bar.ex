defmodule EquuleusWeb.MenuBar do
  @moduledoc """
  Native menu bar for the desktop shell (Phase 2.3 of
  docs/improvement-plan.md) — wired into `Desktop.Window`'s `:menubar`
  option in `Equuleus.Application`.

  Only mounted when running in `:desktop` ui_mode (see
  `Equuleus.Config.ui_mode/0`); `:web` mode (browser dev loop, tests,
  headless CI) never starts a `Desktop.Window`, so this module is never
  invoked there.

  Deliberately thin for now — there's no Settings or onboarding to link to
  yet (future phases), so this is just File → Quit and Help → About.
  """

  use Desktop.Menu

  @impl true
  def mount(menu), do: {:ok, menu}

  @impl true
  def handle_event("quit", menu) do
    Desktop.Window.quit()
    {:noreply, menu}
  end

  def handle_event("about", menu) do
    version = Application.spec(:equuleus, :vsn) |> to_string()

    Desktop.Window.show_notification(
      EquuleusWindow,
      "Equuleus v#{version}",
      title: "About Equuleus"
    )

    {:noreply, menu}
  end

  @impl true
  def handle_info(_msg, menu), do: {:noreply, menu}

  @impl true
  def render(assigns) do
    ~H"""
    <menubar>
      <menu label="File">
        <item onclick="quit">Quit</item>
      </menu>
      <menu label="Help">
        <item onclick="about">About</item>
      </menu>
    </menubar>
    """
  end
end
