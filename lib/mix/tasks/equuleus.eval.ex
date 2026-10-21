defmodule Mix.Tasks.Equuleus.Eval do
  @shortdoc "Runs the grounding/tool-use eval harness against a real backend"

  @moduledoc """
  Runs `Equuleus.Evals`' fixed Q/A cases against a real chat backend (not
  `Req.Test` stubs) and prints a pass/fail report. Also needs a working
  embedding backend — whichever `Equuleus.LLM` is configured for (Ollama by
  default, or OpenAI/Gemini if switched in Settings), independent of the
  chat backend chosen here.

  Boots the app in `:web` UI mode (`EQUULEUS_UI_MODE=web`) so no native
  desktop window opens.

      mix equuleus.eval                  # anthropic backend (needs ANTHROPIC_API_KEY)
      mix equuleus.eval --backend ollama
  """

  use Mix.Task

  @impl true
  def run(args) do
    # config/runtime.exs reads this during app.config, which app.start runs.
    System.put_env("EQUULEUS_UI_MODE", "web")
    Mix.Task.run("app.start")

    {opts, _rest, _invalid} = OptionParser.parse(args, strict: [backend: :string])
    backend = opts[:backend] || "anthropic"

    backend
    |> Equuleus.Evals.run()
    |> Equuleus.Evals.print_report()
  end
end
