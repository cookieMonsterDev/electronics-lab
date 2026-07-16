defmodule Equuleus.LLM.Backend.OllamaLiveTest do
  @moduledoc """
  Hits a locally running Ollama for embed + chat smoke coverage. Skips when
  Ollama is not reachable so CI without the daemon stays green.
  """
  use ExUnit.Case, async: false

  alias Equuleus.LLM.Backend.Ollama

  @ollama_base "http://127.0.0.1:11434"
  @live_opts [req_options: [], receive_timeout: 60_000]

  # `{:skip, reason}` is not a valid setup return on Elixir 1.17 — tag the
  # module instead. `skip: nil` (Ollama up) does not skip; a binary does.
  @ollama_skip_reason (case Req.get("#{@ollama_base}/api/tags",
                              receive_timeout: 500,
                              retry: false
                            ) do
                         {:ok, %{status: 200}} -> nil
                         _ -> "Ollama is not running at #{@ollama_base}"
                       end)
  @moduletag skip: @ollama_skip_reason

  test "available?/1 lists installed models from the local daemon" do
    assert {:ok, models} = Ollama.available?(@live_opts)
    assert is_list(models)
    assert Enum.any?(models, &String.contains?(&1, "nomic-embed-text"))
  end

  test "embed/2 returns vectors from nomic-embed-text" do
    assert {:ok, [vector]} =
             Ollama.embed(
               ["NVIDIA designs GPUs"],
               Keyword.put(@live_opts, :embed_model, "nomic-embed-text")
             )

    assert length(vector) > 100
    assert Enum.all?(vector, &is_number/1)
  end

  test "chat/2 completes a short turn with a local chat model" do
    opts = Keyword.merge(@live_opts, model: "qwen3:8b")

    assert {:ok, response} =
             Ollama.chat(
               [%{role: "user", content: "Reply with exactly the word: pong"}],
               opts
             )

    assert is_binary(response.content)
    assert String.length(response.content) > 0
    assert response.stop_reason in [:end_turn, :stop, :error, :max_tokens]
  end
end
