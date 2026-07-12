defmodule Equuleus.LLMTest.FakeBackend do
  @moduledoc false
  @behaviour Equuleus.LLM.Backend

  @impl true
  def embed(texts, _opts), do: {:ok, Enum.map(texts, fn _ -> [9.9] end)}

  @impl true
  def chat(_messages, _opts), do: {:error, :not_implemented}

  @impl true
  def stream_chat(_messages, _tools, _opts, _pid), do: {:error, :not_implemented}
end

defmodule Equuleus.LLMTest do
  use ExUnit.Case, async: true

  alias Equuleus.LLM

  test "embed/2 delegates to the configured backend (Ollama, by default)" do
    Req.Test.stub(Equuleus.LLM.Backend.Ollama, fn conn ->
      assert conn.request_path == "/api/embed"
      Req.Test.json(conn, %{"embeddings" => [[0.1, 0.2]]})
    end)

    assert {:ok, [[0.1, 0.2]]} = LLM.embed(["hello"])
  end

  test "embed/2 respects an explicit :backend override" do
    assert {:ok, [[9.9]]} = LLM.embed(["hello"], backend: Equuleus.LLMTest.FakeBackend)
  end
end
