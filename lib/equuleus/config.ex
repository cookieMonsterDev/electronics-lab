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
  order is: `Equuleus.Settings` → `Application` config → the caller's
  `default`. A `module`/`key` pair is looked up in `Equuleus.Settings`
  under `"\#{inspect(module)}.\#{key}"` (e.g.
  `"Equuleus.LLM.Backend.Anthropic.api_key"`). Both `Settings.get/2` and
  `get_secret/2` are checked under that key — each schema treats the
  other's stored value as missing — so an empty settings table falls
  through to `Application` config. Keys a module's `config_spec/0`
  declares as `:secret` are looked up with `get_secret/2` first: a plain
  read of an encrypted row fails to decode and, being uncached, would
  otherwise repeat that failed query on every lookup.
  """

  alias Equuleus.Settings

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
    Settings.get("onboarding_completed", false) == true
  end

  @doc """
  Whether the desktop window / browser should open `/welcome` on startup
  even after onboarding has been completed (`\"show_welcome_on_startup\"`).
  """
  @spec show_welcome_on_startup?() :: boolean()
  def show_welcome_on_startup? do
    Settings.get("show_welcome_on_startup", false) == true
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
  `"Equuleus.Edgar.user_agent"`.
  """
  @spec settings_key(module(), atom()) :: String.t()
  def settings_key(module, key), do: "#{inspect(module)}.#{key}"

  # DB override ahead of Application config; the first reader that finds a
  # value wins. Missing/unreadable rows return the sentinel so we fall
  # through to Application config.
  defp resolve(module, key, default) do
    settings_key = settings_key(module, key)

    {first, second} =
      if key in secret_keys(module),
        do: {&Settings.get_secret/2, &Settings.get/2},
        else: {&Settings.get/2, &Settings.get_secret/2}

    with @unset <- first.(settings_key, @unset),
         @unset <- second.(settings_key, @unset) do
      :equuleus |> Application.get_env(module, []) |> Keyword.get(key, default)
    end
  end

  # `config_spec/0` is static per module, so its `:secret` keys are computed
  # once and memoized rather than rebuilt on every lookup.
  defp secret_keys(module) do
    term_key = {__MODULE__, :secret_keys, module}

    case :persistent_term.get(term_key, nil) do
      nil ->
        keys =
          if Code.ensure_loaded?(module) and function_exported?(module, :config_spec, 0),
            do: for(%{key: key, type: :secret} <- module.config_spec(), do: key),
            else: []

        :persistent_term.put(term_key, keys)
        keys

      keys ->
        keys
    end
  end
end
