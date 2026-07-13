defmodule Equuleus.Application do
  # See https://elixir.hexdocs.pm/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children = [
      EquuleusWeb.Telemetry,
      {Phoenix.PubSub, name: Equuleus.PubSub},
      Equuleus.Persistence,
      {Task.Supervisor, name: Equuleus.TaskSupervisor},
      Equuleus.Edgar.RateLimiter,
      # Start a worker by calling: Equuleus.Worker.start_link(arg)
      # {Equuleus.Worker, arg},
      # Start to serve requests, typically the last entry
      EquuleusWeb.Endpoint
    ]

    # See https://elixir.hexdocs.pm/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: Equuleus.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    EquuleusWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
