defmodule Equuleus.Persistence do
  @moduledoc """
  Supervises the database-backed parts of Equuleus as a single restartable
  subtree: `Equuleus.Repo`, its migrator, `Oban`, and
  `Equuleus.Companies.TickerCache`.

  Grouping these together (rather than listing them individually in
  `Equuleus.Application`) is what will let a future workstream restart the
  whole subtree independently when a user switches database files (see
  `docs/improvement-plan.md`, 4.2) — write the new path to the bootstrap
  file, then restart this supervisor — without restarting the desktop
  window or the Phoenix endpoint.
  """

  use Supervisor

  def start_link(init_arg) do
    Supervisor.start_link(__MODULE__, init_arg, name: __MODULE__)
  end

  @impl true
  def init(_init_arg) do
    children = [
      Equuleus.Repo,
      {Ecto.Migrator,
       repos: Application.fetch_env!(:equuleus, :ecto_repos), skip: skip_migrations?()},
      {Oban, Application.fetch_env!(:equuleus, Oban)},
      Equuleus.Companies.TickerCache
    ]

    Supervisor.init(children, strategy: :rest_for_one)
  end

  defp skip_migrations?() do
    # By default, sqlite migrations are run when using a release
    System.get_env("RELEASE_NAME") == nil
  end
end
