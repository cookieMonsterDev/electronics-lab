defmodule Equuleus.Desktop.Dialog do
  @moduledoc """
  Native open/save/directory pickers for `:desktop` ui_mode. In `:web`/
  `:test` every function returns `{:error, :unsupported}` without touching
  `:wx` — use `EquuleusWeb.Components.PathPicker` instead when
  `Equuleus.Config.desktop?/0` is false.

  Reuses the shared `:wx` environment from `Desktop.Env.wx_env/0` (set via
  `:wx.set_env/1`) rather than calling `:wx.new/1` again — a second wx
  main loop is unsafe on macOS. Parent is `:wx.null()` so this module stays
  independent of the app window id.

  Actual `:wx` calls go through `Desktop.Backend.Null.wx_call/3` so
  headless builds without wx don't fail `mix compile --warnings-as-errors`.
  wx style constants below are hardcoded (stable across wxWidgets 2.x/3.x);
  `Desktop.Wx` only exposes the handful the desktop package itself needs.
  """

  import Bitwise, only: [bor: 2]

  alias Desktop.Backend.Null

  @wx_id_ok 5100
  @wx_fd_open 1
  @wx_fd_save 2
  @wx_fd_overwrite_prompt 4
  @wx_fd_file_must_exist 16
  @wx_dd_dir_must_exist 512

  @type extension :: {description :: String.t(), pattern :: String.t()}
  @type opts :: [
          title: String.t(),
          default_path: String.t(),
          extensions: [extension()]
        ]
  @type result :: {:ok, path :: String.t()} | :cancelled | {:error, term()}

  @doc """
  Opens a native "choose an existing file" dialog. Returns `{:ok, path}` if
  the user picked a file, `:cancelled` if they dismissed the dialog, or
  `{:error, :unsupported}` outside `:desktop` ui_mode.

  ## Options

    * `:title` — dialog message/title. Defaults to "Open file".
    * `:default_path` — a file or directory path to open the dialog on.
    * `:extensions` — a list of `{description, wildcard_pattern}` tuples,
      e.g. `[{"SQLite database", "*.db"}]`. An "All files" entry is always
      appended. Omit for an unfiltered picker.
  """
  @spec open_file(opts()) :: result()
  def open_file(opts \\ []) do
    with_dialog(fn parent ->
      file_opts =
        [
          message: Keyword.get(opts, :title, "Open file"),
          style: bor(@wx_fd_open, @wx_fd_file_must_exist)
        ]
        |> with_default_path(opts[:default_path])
        |> with_wildcard(opts[:extensions])

      show_file_dialog(parent, file_opts)
    end)
  end

  @doc """
  Opens a native "save to a new/existing file" dialog (prompts to confirm
  overwrite if the chosen file already exists). Same return shape and
  options as `open_file/1`, with `:title` defaulting to "Save file".
  """
  @spec save_file(opts()) :: result()
  def save_file(opts \\ []) do
    with_dialog(fn parent ->
      file_opts =
        [
          message: Keyword.get(opts, :title, "Save file"),
          style: bor(@wx_fd_save, @wx_fd_overwrite_prompt)
        ]
        |> with_default_path(opts[:default_path])
        |> with_wildcard(opts[:extensions])

      show_file_dialog(parent, file_opts)
    end)
  end

  @doc """
  Opens a native "choose a directory" dialog. Same return shape as
  `open_file/1`. Only `:title` and `:default_path` options apply
  (`:extensions` is meaningless for directories and ignored).
  """
  @spec open_directory(opts()) :: result()
  def open_directory(opts \\ []) do
    with_dialog(fn parent ->
      dir_opts =
        [title: Keyword.get(opts, :title, "Select directory"), style: @wx_dd_dir_must_exist]
        |> with_default_dir(opts[:default_path])

      show_dir_dialog(parent, dir_opts)
    end)
  end

  # --- internals -----------------------------------------------------------

  defp with_dialog(fun) do
    if Equuleus.Config.desktop?() do
      case shared_wx_env() do
        nil ->
          {:error, :wx_unavailable}

        env ->
          Null.wx_call(:wx, :set_env, [env])
          fun.(Null.wx_call(:wx, :null, []))
      end
    else
      {:error, :unsupported}
    end
  end

  # `Desktop.Env` should be up whenever desktop? is true; still guarded
  # since this crosses processes via GenServer.call.
  defp shared_wx_env do
    if Process.whereis(Desktop.Env) do
      Desktop.Env.wx_env()
    end
  catch
    :exit, _ -> nil
  end

  defp show_file_dialog(parent, file_opts) do
    with_native_dialog(:wxFileDialog, parent, file_opts)
  end

  defp show_dir_dialog(parent, dir_opts) do
    with_native_dialog(:wxDirDialog, parent, dir_opts)
  end

  defp with_native_dialog(module, parent, dialog_opts) do
    case Null.wx_call(module, :new, [parent, dialog_opts]) do
      nil ->
        {:error, :wx_unavailable}

      dialog ->
        try do
          case Null.wx_call(module, :showModal, [dialog]) do
            @wx_id_ok -> {:ok, path_string(Null.wx_call(module, :getPath, [dialog]))}
            _ -> :cancelled
          end
        after
          Null.wx_call(module, :destroy, [dialog])
        end
    end
  end

  defp path_string(path) when is_list(path), do: List.to_string(path)
  defp path_string(path) when is_binary(path), do: path
  defp path_string(_), do: ""

  defp with_default_path(file_opts, nil), do: file_opts
  defp with_default_path(file_opts, ""), do: file_opts

  defp with_default_path(file_opts, path) do
    Keyword.merge(file_opts, defaultDir: Path.dirname(path), defaultFile: Path.basename(path))
  end

  defp with_default_dir(dir_opts, nil), do: dir_opts
  defp with_default_dir(dir_opts, ""), do: dir_opts
  defp with_default_dir(dir_opts, path), do: Keyword.put(dir_opts, :defaultPath, path)

  defp with_wildcard(file_opts, nil), do: file_opts
  defp with_wildcard(file_opts, []), do: file_opts

  defp with_wildcard(file_opts, extensions) do
    wildcard =
      extensions
      |> Enum.map(fn {description, pattern} -> "#{description} (#{pattern})|#{pattern}" end)
      |> Enum.join("|")
      |> Kernel.<>("|All files|*")

    Keyword.put(file_opts, :wildCard, wildcard)
  end
end
