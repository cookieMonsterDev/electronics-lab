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

# Equuleus.Vault (secret settings encryption) needs a fixed 32-byte AES-256
# key in test, same spirit as the fixed secret_key_base above — outside
# :test this is derived at runtime from the bootstrap file's
# secret_key_base (see config/runtime.exs), but :test never runs
# Equuleus.Bootstrap, so it gets its own hardcoded, deterministic key here.
config :equuleus, Equuleus.Vault,
  key: :crypto.hash(:sha256, "equuleus-test-vault-key-do-not-use-outside-test")

# Don't run Oban jobs automatically in test; trigger them explicitly.
config :equuleus, Oban, testing: :manual

# Materials storage directory (Phase 4.3). Outside :test this is unset and
# `Equuleus.Materials.materials_dir/0` falls back to
# `Equuleus.Paths.default_materials_dir/0` (the OS user-data dir); in :test we
# pin it to a throwaway tmp directory so the suite never writes uploaded files
# into the real "~/Library/Application Support/Equuleus" (or platform
# equivalent). Individual tests that exercise relocation override this per-test
# with their own `@tag :tmp_dir` directory.
config :equuleus, Equuleus.Materials,
  materials_dir: Path.join(System.tmp_dir!(), "equuleus-test-materials")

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

config :equuleus, Equuleus.LLM.Backend.OpenAI,
  api_key: "test-api-key",
  req_options: [plug: {Req.Test, Equuleus.LLM.Backend.OpenAI}]

config :equuleus, Equuleus.LLM.Backend.Gemini,
  api_key: "test-api-key",
  req_options: [plug: {Req.Test, Equuleus.LLM.Backend.Gemini}]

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
