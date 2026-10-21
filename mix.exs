defmodule Equuleus.MixProject do
  use Mix.Project

  def project do
    [
      app: :equuleus,
      version: "0.1.0",
      elixir: "~> 1.17",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      aliases: aliases(),
      deps: deps(),
      compilers: [:phoenix_live_view] ++ Mix.compilers(),
      listeners: [Phoenix.CodeReloader],
      licenses: ["MIT"]
    ]
  end

  # Configuration for the OTP application.
  #
  # Type `mix help compile.app` for more information.
  def application do
    [
      mod: {Equuleus.Application, []},
      extra_applications: [:logger, :runtime_tools]
    ]
  end

  def cli do
    [
      preferred_envs: [precommit: :test, ci: :test]
    ]
  end

  # Specifies which paths to compile per environment.
  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  # Specifies your project dependencies.
  #
  # Type `mix help deps` for examples and options.
  defp deps do
    [
      {:phoenix, "~> 1.8.9"},
      {:phoenix_ecto, "~> 4.5"},
      {:ecto_sql, "~> 3.13"},
      {:ecto_sqlite3, "~> 0.24.1"},
      {:sqlite_vec, "~> 0.1.0"},
      {:phoenix_html, "~> 4.1"},
      {:phoenix_live_reload, "~> 1.2", only: :dev},
      {:phoenix_live_view, "~> 1.2.0"},
      {:lazy_html, "~> 0.1.11", only: :test},
      {:phoenix_live_dashboard, "~> 0.8.3"},
      {:esbuild, "~> 0.10", runtime: Mix.env() == :dev},
      {:tailwind, "~> 0.5", runtime: Mix.env() == :dev},
      {:heroicons,
       github: "tailwindlabs/heroicons",
       tag: "v2.2.0",
       sparse: "optimized",
       app: false,
       compile: false,
       depth: 1},
      {:daisyui,
       github: "saadeghi/daisyui",
       tag: "v5.5.20",
       sparse: "packages/bundle",
       app: false,
       compile: false,
       depth: 1},
      {:req, "~> 0.5"},
      {:oban, "~> 2.23"},
      {:floki, "~> 0.37"},
      {:mdex, "~> 0.13.3"},
      {:telemetry_metrics, "~> 1.0"},
      {:telemetry_poller, "~> 1.0"},
      {:gettext, "~> 1.0"},
      {:jason, "~> 1.2"},
      {:bandit, "~> 1.5"},
      # Hex's last published release (1.5.3, March 2024) imports
      # `Phoenix.HTML.sigil_e/2`/`sigil_E/2` in `Desktop.Menu`, which no
      # longer exist in current `phoenix_html`/`phoenix_live_view` — breaks
      # `mix compile --warnings-as-errors`. The package's own
      # "Your first Desktop App" guide recommends tracking `master` directly
      # for this reason; master has already dropped that import.
      {:desktop, github: "elixir-desktop/desktop"},
      {:cloak_ecto, "~> 1.3"},
      {:git_hooks, "~> 0.9.0", only: [:dev], runtime: false}
    ]
  end

  # Aliases are shortcuts or tasks specific to the current project.
  # For example, to install project dependencies and perform other setup tasks, run:
  #
  #     $ mix setup
  #
  # See the documentation for `Mix` for more info on aliases.
  defp aliases do
    [
      # git_hooks is a dev-only dep, so its install task doesn't exist in
      # other envs (e.g. `MIX_ENV=prod mix setup`).
      setup:
        ["deps.get", "ecto.setup", "assets.setup", "assets.build"] ++
          if(Mix.env() == :dev, do: ["git_hooks.install"], else: []),
      "ecto.setup": ["ecto.create", "ecto.migrate", "run priv/repo/seeds.exs"],
      "ecto.reset": ["ecto.drop", "ecto.setup"],
      test: ["ecto.create --quiet", "ecto.migrate --quiet", "test"],
      "assets.setup": ["tailwind.install --if-missing", "esbuild.install --if-missing"],
      "assets.build": ["compile", "tailwind equuleus", "esbuild equuleus"],
      "assets.deploy": [
        "tailwind equuleus --minify",
        "esbuild equuleus --minify",
        "phx.digest"
      ],
      # Local convenience: fixes formatting and prunes the lockfile in place.
      precommit: ["compile --warnings-as-errors", "deps.unlock --unused", "format", "test"],
      # Check-only variant for CI: fails instead of rewriting files.
      ci: [
        "compile --warnings-as-errors",
        "deps.unlock --check-unused",
        "format --check-formatted",
        "test"
      ]
    ]
  end
end
