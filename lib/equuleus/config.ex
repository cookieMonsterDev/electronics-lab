defmodule Equuleus.Config do
  @moduledoc """
  Resolves per-module provider configuration — `Equuleus.LLM`, its backends
  (`Equuleus.LLM.Backend.Anthropic`, `Equuleus.LLM.Backend.Ollama`),
  `Equuleus.Edgar`, and `Equuleus.Scraper` — replacing the
  `Application.get_env(:equuleus, __MODULE__, [])` boilerplate that used to be
  copy-pasted across those modules.

  Callers pass the module whose config they want (typically `__MODULE__`)
  plus the key, e.g. `Equuleus.Config.get(Equuleus.Edgar, :user_agent)`.

  `resolve/3` is the single seam through which config is read; right now it
  only checks `Application` config, but it's where a future DB-backed
  settings layer (Phase 3 of the desktop plan) will be inserted ahead of the
  `Application` fallback.
  """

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
  Resolves the `Req` options a caller should use for a request made on
  behalf of `module`: an explicit `:req_options` in `opts` wins, otherwise
  falls back to `module`'s configured `:req_options` (used in tests to
  inject a `Req.Test` plug — see `config/test.exs`), defaulting to `[]`.
  """
  def req_options(module, opts \\ []) do
    Keyword.get(opts, :req_options, get(module, :req_options, []))
  end

  # DB-backed override (Phase 3) will be checked here, ahead of `Application` config.
  defp resolve(module, key, default) do
    :equuleus
    |> Application.get_env(module, [])
    |> Keyword.get(key, default)
  end
end
