defmodule EquuleusWeb.MenuBar do
  @moduledoc """
  Native menu bar for the desktop shell — wired into `Desktop.Window`'s
  `:menubar` option in `Equuleus.Application`.

  Only mounted when running in `:desktop` ui_mode (see
  `Equuleus.Config.ui_mode/0`); `:web` mode (browser dev loop, tests,
  headless CI) never starts a `Desktop.Window`, so this module is never
  invoked there.
  """

  use Desktop.Menu

  @impl true
  def mount(menu), do: {:ok, menu}

  @impl true
  def handle_event("quit", menu) do
    Desktop.Window.quit()
    {:noreply, menu}
  end

  def handle_event("settings", menu) do
    Desktop.Window.load_url(EquuleusWindow, EquuleusWeb.Endpoint.url() <> "/settings")
    {:noreply, menu}
  end

  def handle_event("setup_guide", menu) do
    Desktop.Window.load_url(EquuleusWindow, EquuleusWeb.Endpoint.url() <> "/welcome")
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
        <item onclick="settings">Settings…</item>
        <hr />
        <item onclick="quit">Quit</item>
      </menu>
      <menu label="Help">
        <item onclick="setup_guide">Setup guide</item>
        <item onclick="about">About</item>
      </menu>
    </menubar>
    """
  end
end
