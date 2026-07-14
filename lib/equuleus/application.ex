defmodule Equuleus.Application do
  # See https://elixir.hexdocs.pm/Application.html
  # for more information on OTP Applications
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
        Equuleus.Edgar.RateLimiter,
        # Start a worker by calling: Equuleus.Worker.start_link(arg)
        # {Equuleus.Worker, arg},
        # Start to serve requests, typically the last entry
        EquuleusWeb.Endpoint
      ] ++ desktop_window_children()

    # See https://elixir.hexdocs.pm/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: Equuleus.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Phase 2 of docs/improvement-plan.md: a native window, only in `:desktop`
  # ui_mode (see `Equuleus.Config.ui_mode/0`). `:test` always resolves to
  # `:web`, so this never runs under `mix test` — no `:wx` involvement.
  #
  # `EquuleusWindow` is started last, after `EquuleusWeb.Endpoint` above, so
  # the endpoint is already listening (and its OS-assigned port resolvable
  # via `EquuleusWeb.Endpoint.url/0`, see `Desktop.Endpoint`) by the time the
  # window's `url:` callback is invoked.
  defp desktop_window_children do
    if Equuleus.Config.desktop?() do
      [
        {
          Desktop.Window,
          # Also referenced by `EquuleusWeb.MenuBar` (e.g. to target
          # `Desktop.Window.show_notification/3` for the About dialog, and
          # `Desktop.Window.load_url/2` for Settings / Setup guide).
          # Startup path is `/welcome` until onboarding completes (or when
          # "show welcome on startup" is on) — see `Equuleus.Config.welcome_path/0`.
          app: :equuleus,
          id: EquuleusWindow,
          title: "Equuleus",
          size: {1280, 840},
          menubar: EquuleusWeb.MenuBar,
          url: fn -> EquuleusWeb.Endpoint.url() <> Equuleus.Config.welcome_path() end
        }
      ]
    else
      []
    end
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    EquuleusWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
