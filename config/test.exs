import Config

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
config :equuleus, Equuleus.Repo,
  database: Path.expand("../equuleus_test.db", __DIR__),
  pool_size: 5,
  pool: Ecto.Adapters.SQL.Sandbox

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :equuleus, EquuleusWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "gUa+BkUvQ3tG5r+eDTuPB9L7y55K9gfSwtiULoerZCzyvZHiB7q7dL7EfModMdp6",
  server: false

# In test we don't send emails
config :equuleus, Equuleus.Mailer, adapter: Swoosh.Adapters.Test

# Don't run Oban jobs automatically in test; trigger them explicitly.
config :equuleus, Oban, testing: :manual

config :equuleus, Equuleus.Edgar,
  user_agent: "Equuleus/test (test@example.com)",
  req_options: [plug: {Req.Test, Equuleus.Edgar}, retry: false]

config :equuleus, Equuleus.Scraper,
  user_agent: "Equuleus/test (test@example.com)",
  req_options: [plug: {Req.Test, Equuleus.Scraper}, retry: false]

# Route LLM backend HTTP calls through Req.Test stubs instead of the network.
config :equuleus, Equuleus.LLM.Backend.Ollama,
  req_options: [plug: {Req.Test, Equuleus.LLM.Backend.Ollama}]

config :equuleus, Equuleus.LLM.Backend.Anthropic,
  api_key: "test-api-key",
  req_options: [plug: {Req.Test, Equuleus.LLM.Backend.Anthropic}]

# Disable swoosh api client as it is only required for production adapters
config :swoosh, :api_client, false

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Enable helpful, but potentially expensive runtime checks
config :phoenix_live_view,
  enable_expensive_runtime_checks: true

# Sort query params output of verified routes for robust url comparisons
config :phoenix,
  sort_verified_routes_query_params: true
