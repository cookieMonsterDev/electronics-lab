defmodule EquuleusWeb.DatabaseActions do
  @moduledoc """
  Create / open / upgrade flow for switching the SQLite database, shared by
  `EquuleusWeb.SettingsLive` and `EquuleusWeb.OnboardingLive`.

  Hosts assign `:current_database_path` and `:pending_db_migration`, render
  `EquuleusWeb.Components.SettingsControls.database_controls/1` and
  `db_migration_modal/1`, and route their events here. Every function takes
  and returns the socket.
  """

  import Phoenix.Component, only: [assign: 3]
  import Phoenix.LiveView, only: [put_flash: 3]

  require Logger

  alias Equuleus.Database
  alias Equuleus.Desktop.Dialog

  @db_extensions [{"SQLite database", "*.db"}]

  @doc "Asks for a new database file via the native save dialog, then creates it."
  def create_via_dialog(socket) do
    [title: "Create new database", extensions: @db_extensions]
    |> with_default_path(socket)
    |> Dialog.save_file()
    |> handle_dialog(socket, &create/2)
  end

  @doc "Asks for an existing database file via the native open dialog, then opens it."
  def open_via_dialog(socket) do
    [title: "Open existing database", extensions: @db_extensions]
    |> with_default_path(socket)
    |> Dialog.open_file()
    |> handle_dialog(socket, &open/2)
  end

  @doc "Creates a fresh database at `path` and switches to it."
  def create(socket, path) do
    case Database.create_new(path) do
      :ok ->
        put_flash(socket, :info, "Created and switched to #{Path.basename(path)}.")

      {:error, {:restart_failed, _reason}} ->
        put_flash(socket, :error, Database.restart_failed_message(path))

      {:error, reason} ->
        put_flash(
          socket,
          :error,
          "Couldn't create the database: #{Database.describe_error(reason)}."
        )
    end
  end

  @doc """
  Opens the database at `path`, or stores it in `:pending_db_migration` when
  it needs a schema upgrade the user must confirm first.
  """
  def open(socket, path) do
    case Database.open(path) do
      :ok ->
        put_flash(socket, :info, "Switched to #{Path.basename(path)}.")

      {:needs_migration, pending} ->
        assign(socket, :pending_db_migration, %{path: path, count: length(pending)})

      {:error, {:restart_failed, _reason}} ->
        put_flash(socket, :error, Database.restart_failed_message(path))

      {:error, reason} ->
        put_flash(socket, :error, "Can't open that database: #{Database.describe_error(reason)}.")
    end
  end

  @doc "Backs up and upgrades the database awaiting confirmation, then switches to it."
  def confirm_migration(socket) do
    case socket.assigns.pending_db_migration do
      nil ->
        socket

      %{path: path} ->
        socket = assign(socket, :pending_db_migration, nil)

        case Database.backup_for_migration(path) do
          {:ok, _backup} ->
            switch(socket, path)

          {:error, reason} ->
            put_flash(
              socket,
              :error,
              "Couldn't back up the database before upgrading: #{Database.describe_error(reason)}."
            )
        end
    end
  end

  @doc "Flash for a native file/directory dialog that failed to open."
  def dialog_error(socket, reason) do
    Logger.warning("Native file dialog failed: #{inspect(reason)}")
    put_flash(socket, :error, "Couldn't open the file dialog. Please try again.")
  end

  defp switch(socket, path) do
    case Database.switch_to(path) do
      :ok ->
        put_flash(socket, :info, "Switched to #{Path.basename(path)}.")

      {:error, {:restart_failed, _reason}} ->
        put_flash(socket, :error, Database.restart_failed_message(path))
    end
  end

  defp with_default_path(opts, socket),
    do: Keyword.put(opts, :default_path, socket.assigns.current_database_path)

  defp handle_dialog({:ok, path}, socket, action), do: action.(socket, path)
  defp handle_dialog(:cancelled, socket, _action), do: socket
  defp handle_dialog({:error, reason}, socket, _action), do: dialog_error(socket, reason)
end
