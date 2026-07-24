defmodule Equuleus.Application do
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children =
      [
        EquuleusWeb.Telemetry,
        {Phoenix.PubSub, name: Equuleus.PubSub},
        Equuleus.Vault,
        Equuleus.Persistence,
        {Task.Supervisor, name: Equuleus.TaskSupervisor},
        Equuleus.Chat.RunTracker,
        Equuleus.Edgar.RateLimiter,
        EquuleusWeb.Endpoint
      ] ++ desktop_window_children()

    opts = [strategy: :one_for_one, name: Equuleus.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Native window only in `:desktop` ui_mode (`Equuleus.Config.desktop?/0`).
  # Started after the endpoint so `url:` can resolve the listening port.
  defp desktop_window_children do
    if Equuleus.Config.desktop?() do
      [
        {
          Desktop.Window,
          app: :equuleus,
          id: EquuleusWindow,
          title: "Equuleus",
          size: {1280, 840},
          # `priv/icon.png` — window/taskbar. macOS Dock uses `macos/Equuleus.app`.
          icon: "icon.png",
          menubar: EquuleusWeb.MenuBar,
          url: fn -> EquuleusWeb.Endpoint.url() <> Equuleus.Config.welcome_path() end
        }
      ]
    else
      []
    end
  end

  @impl true
  def config_change(changed, _new, removed) do
    EquuleusWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
