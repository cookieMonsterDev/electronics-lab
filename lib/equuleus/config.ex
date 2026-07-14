defmodule Equuleus.Config do
  @moduledoc """
  Resolves per-module provider configuration — `Equuleus.LLM`, its backends
  (`Equuleus.LLM.Backend.Anthropic`, `Equuleus.LLM.Backend.Ollama`),
  `Equuleus.Edgar`, and `Equuleus.Scraper` — replacing the
  `Application.get_env(:equuleus, __MODULE__, [])` boilerplate that used to be
  copy-pasted across those modules.

  Callers pass the module whose config they want (typically `__MODULE__`)
  plus the key, e.g. `Equuleus.Config.get(Equuleus.Edgar, :user_agent)`.

  `resolve/3` is the single seam through which config is read. Resolution
  order is: `Equuleus.Settings` (a DB-backed override, Phase 3 of the
  desktop plan) → `Application` config → the caller's `default`. A
  `module`/`key` pair is looked up in `Equuleus.Settings` under the string
  key `"\#{inspect(module)}.\#{key}"`, e.g.
  `"Equuleus.LLM.Backend.Anthropic.api_key"` — so a Settings UI (see
  `EquuleusWeb.SettingsLive`) writes overrides with
  `Equuleus.Settings.put(Equuleus.Config.settings_key(module, key), value)`
  and every existing caller of `get/3`/`fetch!/2` picks them up for free.
  Both `Equuleus.Settings.get/2` and `get_secret/2` are checked under that
  same key — `get/3` has no way to know ahead of time whether a given
  `module`/`key` pair (e.g. a backend's `:api_key`, an encrypted setting)
  was written via `put/2` or `put_secret/2`, and each schema safely treats
  the other's stored value as "not found" rather than misdecoding it (see
  `Equuleus.Settings`'s moduledoc), so trying both is harmless for the miss
  case and required for the hit case. Until something writes to
  `Equuleus.Settings`, this is a no-op: an empty `settings` table falls
  straight through to `Application` config exactly as before.
  """

  # Sentinel passed as `Equuleus.Settings.get/2`'s default so a settings row
  # legitimately storing `nil` isn't confused with "no override set".
  @unset :__equuleus_config_unset__

  @doc """
  Fetches `key` from `module`'s configuration (`config :equuleus, module,
  ...`), falling back to `default` when absent.
  """
  def get(module, key, default \\ nil) do
    resolve(module, key, default)
  end

  @doc """
  Like `get/3`, but raises when `module` has no configured `key` — for
  settings the app can't function without (e.g. a required user agent).
  """
  def fetch!(module, key) do
    case get(module, key) do
      nil -> raise KeyError, key: key, term: Application.get_env(:equuleus, module, [])
      value -> value
    end
  end

  @doc """
  The desktop shell's UI mode: `:desktop` (a native `Desktop.Window` is
  started, see `Equuleus.Application`) or `:web` (plain Bandit-served
  Phoenix endpoint, no window — the `mix phx.server` + browser dev loop,
  and always the case in `:test`).

  Resolved in `config/runtime.exs`: forced to `:web` in `:test` with no
  override; in `:dev`/`:prod` defaults to `:desktop`, overridable via
  `EQUULEUS_UI_MODE=web` or the `desktop` package's own `NO_WX` env var.
  """
  @spec ui_mode() :: :desktop | :web
  def ui_mode do
    Application.fetch_env!(:equuleus, :ui_mode)
  end

  @doc "`true` when running with a native `Desktop.Window` (see `ui_mode/0`)."
  @spec desktop?() :: boolean()
  def desktop? do
    ui_mode() == :desktop
  end

  @doc """
  Whether the first-run onboarding wizard has been finished at least once
  for the current database (`\"onboarding_completed\"` setting).
  """
  @spec onboarding_completed?() :: boolean()
  def onboarding_completed? do
    Equuleus.Settings.get("onboarding_completed", false) == true
  end

  @doc """
  Whether the desktop window / browser should open `/welcome` on startup
  even after onboarding has been completed (`\"show_welcome_on_startup\"`).
  """
  @spec show_welcome_on_startup?() :: boolean()
  def show_welcome_on_startup? do
    Equuleus.Settings.get("show_welcome_on_startup", false) == true
  end

  @doc """
  Path the desktop window should load on launch: `/welcome` until onboarding
  is complete, or whenever `show_welcome_on_startup?/0` is true; otherwise `/`.
  """
  @spec welcome_path() :: String.t()
  def welcome_path do
    if not onboarding_completed?() or show_welcome_on_startup?() do
      "/welcome"
    else
      "/"
    end
  end

  @doc """
  Resolves the `Req` options a caller should use for a request made on
  behalf of `module`: an explicit `:req_options` in `opts` wins, otherwise
  falls back to `module`'s configured `:req_options` (used in tests to
  inject a `Req.Test` plug — see `config/test.exs`), defaulting to `[]`.
  """
  def req_options(module, opts \\ []) do
    Keyword.get(opts, :req_options, get(module, :req_options, []))
  end

  @doc """
  The `Equuleus.Settings` key a `module`/`key` config pair is stored under,
  e.g. `settings_key(Equuleus.Edgar, :user_agent)` #=>
  `"Equuleus.Edgar.user_agent"`. Exposed so a future Settings UI (or any
  other writer of DB-backed overrides) composes the same key `resolve/3`
  reads.
  """
  @spec settings_key(module(), atom()) :: String.t()
  def settings_key(module, key), do: "#{inspect(module)}.#{key}"

  # DB-backed override (Phase 3), checked here ahead of `Application`
  # config. `Equuleus.Settings.get/2`/`get_secret/2` treat a missing,
  # unreadable, or wrong-schema settings row as "no override" and return
  # the sentinel default below, so this falls straight through to
  # `Application` config when nothing has been written to the DB — see
  # `Equuleus.Settings`'s moduledoc.
  defp resolve(module, key, default) do
    settings_key = settings_key(module, key)

    case Equuleus.Settings.get(settings_key, @unset) do
      @unset ->
        case Equuleus.Settings.get_secret(settings_key, @unset) do
          @unset ->
            :equuleus
            |> Application.get_env(module, [])
            |> Keyword.get(key, default)

          value ->
            value
        end

      value ->
        value
    end
  end
end
