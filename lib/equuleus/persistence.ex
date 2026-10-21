defmodule Equuleus.Persistence do
  @moduledoc """
  Supervises database-backed parts of Equuleus as one restartable subtree:
  `Equuleus.Repo`, migrator, `Oban`, `Equuleus.Companies.TickerCache`, and
  `Equuleus.Settings.Cache`.

  The migrator always runs (not only in releases): the app is launched via
  `mix phx.server`, and a database switch relies on it to build the schema
  of a freshly created file or upgrade an older one.

  Grouped so a database switch can restart this subtree (after writing the
  new path to the bootstrap file) without restarting the desktop window or
  Phoenix endpoint. Restarting this subtree also drops the settings ETS
  cache (its owner lives here).
  """

  use Supervisor

  def start_link(init_arg) do
    Supervisor.start_link(__MODULE__, init_arg, name: __MODULE__)
  end

  @impl true
  def init(_init_arg) do
    children = [
      Equuleus.Repo,
      {Ecto.Migrator, repos: Application.fetch_env!(:equuleus, :ecto_repos)},
      {Oban, Application.fetch_env!(:equuleus, Oban)},
      Equuleus.Companies.TickerCache,
      Equuleus.Settings.Cache
    ]

    Supervisor.init(children, strategy: :rest_for_one)
  end
end
