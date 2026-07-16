# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

config :equuleus,
  ecto_repos: [Equuleus.Repo],
  generators: [timestamp_type: :utc_datetime]

# `:desktop | :web` — whether to start a native `Desktop.Window`. Compile-time
# safety net; real resolution is in config/runtime.exs (`Equuleus.Config.ui_mode/0`).
config :equuleus, :ui_mode, :web

# Background jobs (sync/ingest/embed), backed by SQLite via the Lite engine.
# Concurrency is kept low across the board since SQLite handles a single
# writer at a time; ingest/embed are capped tighter to avoid starving sync.
# `sync` itself is capped at 2 (not higher): each CompanySync job is already
# globally serialized through Edgar.RateLimiter (~9 req/s), so extra sync
# concurrency wouldn't speed up ingestion — it would only add write-lock
# contention against ingest/embed and LiveView reads.
config :equuleus, Oban,
  engine: Oban.Engines.Lite,
  repo: Equuleus.Repo,
  queues: [sync: 2, ingest: 2, embed: 2],
  plugins: [
    # Drop completed/discarded/cancelled jobs after 7 days so the SQLite
    # oban_jobs table doesn't grow unboundedly on long-lived installs.
    {Oban.Plugins.Pruner, max_age: 60 * 60 * 24 * 7},
    {Oban.Plugins.Cron,
     crontab: [
       # Sundays at 03:00 — SEC's own bulk ticker file rebuilds nightly.
       {"0 3 * * 0", Equuleus.Workers.RefreshTickerCache}
     ]}
  ]

# Configure the endpoint
config :equuleus, EquuleusWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: EquuleusWeb.ErrorHTML, json: EquuleusWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: Equuleus.PubSub,
  live_view: [signing_salt: "X7ePUkEj"]

# Configure LiveView
config :phoenix_live_view,
  # the attribute set on all root tags. Used for Phoenix.LiveView.ColocatedCSS.
  root_tag_attribute: "phx-r"

config :equuleus, Equuleus.Edgar,
  user_agent: "Equuleus/0.1 (set EDGAR_USER_AGENT to your app name + contact email)"

config :equuleus, Equuleus.Scraper,
  user_agent: "Equuleus/0.1 (set SCRAPER_USER_AGENT to your app name + contact email)"

# Configure esbuild (the version is required)
config :esbuild,
  version: "0.25.4",
  equuleus: [
    args:
      ~w(js/app.js --bundle --target=es2022 --outdir=../priv/static/assets/js --external:/fonts/* --external:/images/* --alias:@=.),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure tailwind (the version is required)
config :tailwind,
  version: "4.3.0",
  equuleus: [
    args: ~w(
      --input=assets/css/app.css
      --output=priv/static/assets/css/app.css
    ),
    cd: Path.expand("..", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
