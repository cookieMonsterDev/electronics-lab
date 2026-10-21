defmodule Equuleus.LLM.Backend.OllamaLiveTest do
  @moduledoc """
  Hits a locally running Ollama (`OLLAMA_BASE_URL`, default
  `http://localhost:11434`; models `nomic-embed-text` and `qwen3:8b`
  pulled) for embed + chat smoke coverage.
  Tagged `:live`, which `test/test_helper.exs` excludes by default; run with
  `mix test --include live`.
  """
  use ExUnit.Case, async: false

  alias Equuleus.LLM.Backend.Ollama

  @moduletag :live

  @live_opts [req_options: [], receive_timeout: 60_000]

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
