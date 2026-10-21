# `:live` tests call real external services (e.g. a local Ollama daemon);
# opt in with `mix test --include live`.
ExUnit.start(exclude: [:live])
Ecto.Adapters.SQL.Sandbox.mode(Equuleus.Repo, :manual)
