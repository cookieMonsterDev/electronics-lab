defmodule Equuleus.Paths do
  @moduledoc """
  Resolves OS-standard filesystem locations for Equuleus's persistent data.

  Settings will eventually live in the SQLite database itself (see
  `docs/improvement-plan.md`, Phase 3), but the database file's *own* path
  can't — something has to know where to open the database before the
  database exists. That "tier 0" bootstrapping lives here: a platform user
  data directory (resolved via `:filename.basedir/2`), plus the default
  locations for the database file and the materials directory that hang off
  it.

  This module only computes and creates directories; it does not know
  anything about the bootstrap *file* (see `Equuleus.Bootstrap`) or about
  Ecto/Repo configuration.
  """

  @app_name ~c"Equuleus"

  @doc """
  The platform-standard per-user data directory for Equuleus, creating it if
  it doesn't already exist.

  Resolves to, for example:

    * `~/Library/Application Support/Equuleus` on macOS
    * `%APPDATA%\\Equuleus` on Windows
    * `~/.local/share/equuleus` on Linux

  """
  @spec data_dir() :: Path.t()
  def data_dir do
    dir = :filename.basedir(:user_data, @app_name) |> to_string()
    File.mkdir_p!(dir)
    dir
  end

  @doc "The default path for the main SQLite database file."
  @spec default_database_path() :: Path.t()
  def default_database_path do
    Path.join(data_dir(), "equuleus.db")
  end

  @doc """
  The default directory for user-ingested material files, creating it if it
  doesn't already exist.
  """
  @spec default_materials_dir() :: Path.t()
  def default_materials_dir do
    dir = Path.join(data_dir(), "materials")
    File.mkdir_p!(dir)
    dir
  end

  @doc "The path of the bootstrap file (see `Equuleus.Bootstrap`)."
  @spec bootstrap_path() :: Path.t()
  def bootstrap_path do
    Path.join(data_dir(), "bootstrap.json")
  end
end
