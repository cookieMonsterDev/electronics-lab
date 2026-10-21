# `:live` tests call real external services (e.g. a local Ollama daemon);
# opt in with `mix test --include live`.
# Streaming backends run their HTTP request in a supervised task, so under
# load the first delta can take longer than ExUnit's 100ms default to arrive.
ExUnit.start(exclude: [:live], assert_receive_timeout: 1_000)
Ecto.Adapters.SQL.Sandbox.mode(Equuleus.Repo, :manual)
