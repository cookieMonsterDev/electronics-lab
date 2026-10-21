import Config

# Load sqlite-vec for vector similarity search in all environments.
#
# SQLite serializes writes across the whole file, so `busy_timeout` matters
# far more here than the connection pool size: with several Oban workers
# (queues in config.exs) plus LiveView reads sharing one writer, a write that
# holds the lock for a couple of seconds must make waiting callers queue, not
# fail. journal_mode/cache_size/temp_store already match ecto_sqlite3's own
# defaults (wal / -64_000 / memory) — pinned explicitly so they don't
# silently drift if that adapter default ever changes.
config :equuleus, Equuleus.Repo,
  load_extensions: [SqliteVec.path()],
  journal_mode: :wal,
  synchronous: :normal,
  busy_timeout: 30_000,
  cache_size: -64_000,
  temp_store: :memory

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.
# The block below contains prod specific runtime configuration.

# ui_mode: `:test` is always `:web` (no display / no :wx). `:dev`/`:prod`
# default to `:desktop`, overridable via EQUULEUS_UI_MODE=web or NO_WX.
ui_mode =
  cond do
    config_env() == :test -> :web
    System.get_env("EQUULEUS_UI_MODE") == "web" -> :web
    System.get_env("NO_WX") in ["1", "true"] -> :web
    true -> :desktop
  end

config :equuleus, :ui_mode, ui_mode

# `:web` mode (browser dev loop, tests, headless CI) must involve zero
# `:wx`. Force `desktop`'s own backend selection to the browser fallback
# rather than relying solely on `NO_WX` being set upstream — merely
# depending on `:desktop` starts its `Desktop.Env` regardless of whether we
# ever start a `Desktop.Window`, so this is belt-and-suspenders for the
# hard "no display touched in test" requirement.
if ui_mode == :web do
  config :desktop, :backend, :browser
end

# ## Using releases
#
# If you use `mix release`, you need to explicitly enable the server
# by passing the PHX_SERVER=true when you start it:
#
#     PHX_SERVER=true bin/equuleus start
#
# Alternatively, you can use `mix phx.gen.release` to generate a `bin/server`
# script that automatically sets the env var above.
#
# This whole block is skipped for `:test` — it keeps its own fixed
# `http: [ip: {127, 0, 0, 1}, port: 4002], server: false` from
# config/test.exs untouched.
unless config_env() == :test do
  if ui_mode == :desktop do
    # elixir-desktop convention: no `mix phx.server` wrapper starts this
    # manually in desktop mode, so the endpoint must self-start; bind to
    # loopback only with an OS-assigned port (nothing exposed on the
    # network — `Desktop.Window`'s `url:` callback resolves the actual
    # port via `EquuleusWeb.Endpoint.url/0`, see `Desktop.Endpoint`).
    config :equuleus, EquuleusWeb.Endpoint,
      server: true,
      http: [ip: {127, 0, 0, 1}, port: 0]
  else
    # `:web` mode keeps the existing fast dev loop: `mix phx.server` sets
    # PHX_SERVER itself, and a fixed port is expected for browsing to
    # `localhost:4000`.
    if System.get_env("PHX_SERVER") do
      config :equuleus, EquuleusWeb.Endpoint, server: true
    end

    config :equuleus, EquuleusWeb.Endpoint,
      http: [port: String.to_integer(System.get_env("PORT", "4000"))]
  end
end

# SEC's fair-access policy requires a descriptive User-Agent with a real
# contact so they can reach you if this app's traffic ever needs throttling.
# Only set when present, so this doesn't clobber config/test.exs's stub value
# (this file loads after it) or config.exs's dev/prod placeholder default.
if user_agent = System.get_env("EDGAR_USER_AGENT") do
  config :equuleus, Equuleus.Edgar, user_agent: user_agent
end

# Same fair-access spirit as EDGAR_USER_AGENT above, for Equuleus.Scraper's
# article fetches (Materials' URL ingestion).
if user_agent = System.get_env("SCRAPER_USER_AGENT") do
  config :equuleus, Equuleus.Scraper, user_agent: user_agent
end

config :equuleus, Equuleus.LLM.Backend.Ollama,
  base_url: System.get_env("OLLAMA_BASE_URL", "http://localhost:11434"),
  chat_model: System.get_env("OLLAMA_CHAT_MODEL", "qwen3"),
  embed_model: System.get_env("OLLAMA_EMBED_MODEL", "nomic-embed-text")

config :equuleus, Equuleus.LLM.Backend.Anthropic,
  base_url: "https://api.anthropic.com",
  chat_model: System.get_env("ANTHROPIC_CHAT_MODEL", "claude-opus-4-8"),
  max_tokens: 16_000

config :equuleus, Equuleus.LLM.Backend.OpenAI,
  base_url: "https://api.openai.com/v1",
  chat_model: System.get_env("OPENAI_CHAT_MODEL", "gpt-4.1"),
  embed_model: System.get_env("OPENAI_EMBED_MODEL", "text-embedding-3-small")

config :equuleus, Equuleus.LLM.Backend.Gemini,
  base_url: "https://generativelanguage.googleapis.com/v1beta",
  chat_model: System.get_env("GEMINI_CHAT_MODEL", "gemini-3.5-flash"),
  embed_model: System.get_env("GEMINI_EMBED_MODEL", "gemini-embedding-001")

# Default embedding backend for Equuleus.RAG. Switchable to "openai" or
# "gemini" from the Settings screen (stored in Equuleus.Settings, which takes
# precedence over this); Anthropic has no embeddings endpoint, so it can't
# be used here.
config :equuleus, Equuleus.LLM, embed_backend: "ollama"

# Only set each key when present, so the test environment's stub keys (set
# in config/test.exs) aren't clobbered by this file loading after it.
if api_key = System.get_env("ANTHROPIC_API_KEY") do
  config :equuleus, Equuleus.LLM.Backend.Anthropic, api_key: api_key
end

if api_key = System.get_env("OPENAI_API_KEY") do
  config :equuleus, Equuleus.LLM.Backend.OpenAI, api_key: api_key
end

# Google's Gemini Developer API docs and SDKs treat GEMINI_API_KEY as the
# primary env var for this API (GOOGLE_API_KEY also works in some SDKs but
# is ambiguous with other Google Cloud APIs), so that's the only one this
# app recognizes.
if api_key = System.get_env("GEMINI_API_KEY") do
  config :equuleus, Equuleus.LLM.Backend.Gemini, api_key: api_key
end

if config_env() == :dev do
  # Reload browser tabs when matching files change.
  config :equuleus, EquuleusWeb.Endpoint,
    live_reload: [
      web_console_logger: true,
      patterns: [
        # Static assets, except user uploads
        ~r"priv/static/(?!uploads/).*\.(js|css|png|jpeg|jpg|gif|svg)$",
        # Gettext translations
        ~r"priv/gettext/.*\.po$",
        # Router, Controllers, LiveViews and LiveComponents
        ~r"lib/equuleus_web/router\.ex$",
        ~r"lib/equuleus_web/(controllers|live|components)/.*\.(ex|heex)$"
      ]
    ]
end

# The database path and the secret_key_base used to sign/encrypt local
# session cookies are resolved via a bootstrap file in the OS-standard
# per-user data directory (see Equuleus.Paths / Equuleus.Bootstrap) instead
# of required env vars, in both :dev and :prod — this is what lets the app
# run as a self-contained desktop install with no env/terminal setup. The
# :test environment is exempt: it keeps its fixed equuleus_test.db +
# Ecto.Adapters.SQL.Sandbox setup from config/test.exs untouched.
#
# DATABASE_PATH remains a supported override for the existing dev workflow
# of a repo-local database file — e.g. a dev README can set
# DATABASE_PATH=./equuleus_dev.db to keep the repo checkout self-contained
# instead of using the OS user-data directory.
unless config_env() == :test do
  bootstrap = Equuleus.Bootstrap.load_or_create()

  database_path = System.get_env("DATABASE_PATH") || bootstrap.database_path

  config :equuleus, Equuleus.Repo,
    database: database_path,
    # SQLite still has a single writer regardless of pool size — a bigger
    # pool only buys concurrent readers and more lock-contention retries
    # under `busy_timeout`. Oban alone can run up to 6 workers (sync /
    # ingest / embed queues at 2 each) plus LiveView reads, so default 8
    # covers peak checkout demand without chasing every possible reader.
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "8")

  config :equuleus, EquuleusWeb.Endpoint, secret_key_base: bootstrap.secret_key_base

  # Equuleus.Vault (secret settings encryption, see Equuleus.Settings)
  # derives its AES-256-GCM key from the same per-install secret, hashed
  # down to 32 bytes — no separate key file, no extra setup step.
  config :equuleus, Equuleus.Vault, key: :crypto.hash(:sha256, bootstrap.secret_key_base)
end

if config_env() == :prod and ui_mode != :desktop do
  host = System.get_env("PHX_HOST") || "example.com"

  config :equuleus, EquuleusWeb.Endpoint,
    url: [host: host, port: 443, scheme: "https"],
    http: [
      # Enable IPv6 and bind on all interfaces.
      # Set it to  {0, 0, 0, 0, 0, 0, 0, 1} for local network only access.
      # See the documentation on https://bandit.hexdocs.pm/Bandit.html#t:options/0
      # for details about using IPv6 vs IPv4 and loopback vs public addresses.
      ip: {0, 0, 0, 0, 0, 0, 0, 0}
    ]
end
