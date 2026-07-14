defmodule Equuleus.Desktop.Dialog do
  @moduledoc """
  Native "Open file…" / "Save file…" / "Select directory…" pickers for
  `:desktop` ui_mode (Phase 4.1 of `docs/improvement-plan.md`), backing
  4.2's database-switch UI and 4.3's materials-directory setting.

  In `:web`/`:test` ui_mode (see `Equuleus.Config.ui_mode/0` — always
  `:web` under `mix test`, no display available) every function here
  returns `{:error, :unsupported}` immediately, without touching `:wx` at
  all. Callers should render `EquuleusWeb.Components.PathPicker` instead
  whenever `Equuleus.Config.desktop?/0` is `false`.

  ## Sharing the app's `:wx` environment

  A `Desktop.Window` (started by `Equuleus.Application` in `:desktop`
  mode) doesn't own its `:wx` environment exclusively — `:wx.new/1` and the
  resulting environment are created once, by `Desktop.Env` (part of the
  `:desktop` OTP application's own supervision tree, started automatically
  whenever the `:desktop` dependency application starts — independent of
  whether we ever start a `Desktop.Window` child). `Desktop.Env` exposes
  that environment cross-process via `Desktop.Env.wx_env/0`
  (`GenServer.call/2`, safe to invoke from any process, e.g. the LiveView
  process handling a "Choose database file…" click).

  Every dialog call here fetches that shared environment and adopts it in
  the calling process with `:wx.set_env/1` before creating a
  `wxFileDialog`/`wxDirDialog`, then creates+shows+destroys the dialog
  synchronously (blocking the caller — typically a LiveView process — for
  as long as the modal is open, which is expected for a "wait for the
  user" native dialog). This deliberately **reuses** the app's one wx
  environment rather than calling `:wx.new/1` a second time: a second
  independent wx main loop/display connection alongside the window's is
  unsafe on macOS (Cocoa's application object is a process-wide singleton),
  so sharing `Desktop.Env`'s environment is the only correct approach here,
  not just the most convenient one.

  We deliberately pass `:wx.null()` as the dialog's parent window rather
  than looking up `Desktop.Window.frame(EquuleusWindow)` — that would tie
  this generic module to the app's specific window id for a purely
  cosmetic benefit (dialog centering/parenting). A parent-less modal dialog
  still blocks the whole application, which is all that matters here.

  ## Why `Desktop.Backend.Null.wx_call/3` instead of calling `:wxFileDialog`
  directly

  Every actual `:wx` call below goes through
  `Desktop.Backend.Null.wx_call/3` (the same indirection `deps/desktop`
  itself uses throughout `Desktop.Backend.Wx`) instead of a literal
  `:wxFileDialog.new(...)`-style remote call. `apply/3` with a runtime
  module argument is invisible to the compiler's cross-reference checks;
  a literal call to a module that may not be compiled into the current OTP
  install (e.g. a headless Linux build without `wx`'s native
  dependencies) would trip `mix compile --warnings-as-errors`'s "undefined
  function" check even though the call is only ever reached behind the
  `Equuleus.Config.desktop?/0` guard below. `Null.wx_call/3` also already
  handles the `NO_WX` escape hatch and missing-module case uniformly,
  returning `nil` instead of raising.

  ## wx style/return-code constants

  wxWidgets' `wxID_OK`, `wxFD_OPEN`, `wxFD_SAVE`, `wxFD_OVERWRITE_PROMPT`,
  `wxFD_FILE_MUST_EXIST`, and `wxDD_DIR_MUST_EXIST` aren't exposed by
  `Desktop.Wx` (it only defines the handful of constants the `desktop`
  package itself needs). Their integer values are hardcoded below,
  confirmed against this dev machine's `wx-2.5.3` headers
  (`wx/include/wx.hrl`, Homebrew Erlang) — these specific values are part
  of wxWidgets' stable public API and have been unchanged across 2.x/3.x
  on every platform `desktop` targets, so hardcoding them here mirrors
  `Desktop.Wx.Compile`'s own header-free fallback table for exactly the
  same class of constant.

  ## Manual verification status

  `:wx` is confirmed available in this dev environment
  (`wx-2.5.3`/Homebrew Erlang), and the functions/arities called below
  (`wxFileDialog.new/2`, `showModal/1`, `getPath/1`, `destroy/1`, and the
  `wxDirDialog` equivalents, plus `wx.null/0`) were confirmed to exist via
  `module_info/1`. Actually driving a real native Open/Save/directory
  dialog end-to-end wasn't performed — GUI click interaction can't be
  scripted safely/reliably by this agent — so, as with
  `Equuleus.Materials.TextExtractor.pdftotext_available?/0` and
  `Equuleus.LLM.Backend.Ollama.available?/0` (Phase 2.4), desktop-mode
  behavior here is verified by reading the dependency's source and
  compiling cleanly, not by an automated desktop-mode test. CI only ever
  runs in `:web` mode, so this module's tests cover the `:web`/unsupported
  path completely; the desktop path needs a one-time manual smoke test
  (run `mix phx.server` — or just launch the app — in `:desktop` ui_mode
  and click through each of the three dialogs) before shipping 4.2/4.3.
  """

  import Bitwise, only: [bor: 2]

  alias Desktop.Backend.Null

  # See "wx style/return-code constants" above.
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

  # `Desktop.Env` is started as part of the `:desktop` OTP application's
  # own supervision tree (see moduledoc), so it should always be up
  # whenever `Equuleus.Config.desktop?/0` is true — guarded defensively
  # anyway since this crosses a process boundary via `GenServer.call/2`.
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
