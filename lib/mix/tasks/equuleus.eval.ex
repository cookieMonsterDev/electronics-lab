defmodule Mix.Tasks.Equuleus.Eval do
  @shortdoc "Runs the grounding/tool-use eval harness against a real backend"

  @moduledoc """
  Runs `Equuleus.Evals`' fixed Q/A cases against a real chat backend (not
  `Req.Test` stubs) and prints a pass/fail report — see `docs/build-plan.md`
  §6.4. Needs a real local embedding model (Ollama) regardless of chat
  backend, since `Equuleus.LLM` always embeds locally.

      mix equuleus.eval                  # anthropic backend (needs ANTHROPIC_API_KEY)
      mix equuleus.eval --backend ollama
  """

  use Mix.Task

  @impl true
  def run(args) do
    Mix.Task.run("app.start")

    {opts, _rest, _invalid} = OptionParser.parse(args, strict: [backend: :string])
    backend = opts[:backend] || "anthropic"

    backend
    |> Equuleus.Evals.run()
    |> Equuleus.Evals.print_report()
  end
end
