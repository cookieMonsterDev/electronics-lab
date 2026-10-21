defmodule Equuleus.LLMTest.FakeBackend do
  @moduledoc false
  @behaviour Equuleus.LLM.Backend

  @impl true
  def embed(texts, _opts), do: {:ok, Enum.map(texts, fn _ -> [9.9] end)}

  @impl true
  def chat(_messages, _opts), do: {:error, :not_implemented}

  @impl true
  def stream_chat(_messages, _tools, _opts, _pid), do: {:error, :not_implemented}

  @impl true
  def encode_messages(messages), do: messages

  @impl true
  def encode_tools(tools), do: tools

  @impl true
  def config_spec, do: []

  @impl true
  def capabilities, do: [:embeddings]

  @impl true
  def test_connection(_opts), do: {:error, :not_implemented}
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

  test "backend_module/1 resolves both string and atom conversation backend names" do
    assert LLM.backend_module("anthropic") == {:ok, Equuleus.LLM.Backend.Anthropic}
    assert LLM.backend_module("ollama") == {:ok, Equuleus.LLM.Backend.Ollama}
    assert LLM.backend_module(:anthropic) == {:ok, Equuleus.LLM.Backend.Anthropic}
  end

  test "backend_module/1 returns an error tuple for an unregistered backend name instead of raising" do
    assert LLM.backend_module("made-up") == {:error, :unknown_backend}
    assert LLM.backend_module(:made_up) == {:error, :unknown_backend}
  end

  test "default_model/1 returns nil for an unknown backend instead of raising" do
    assert LLM.default_model("made-up") == nil
  end

  test "stream_chat/5 and encode_*/2 return an error tuple for an unknown backend without hitting the network" do
    assert {:error, :unknown_backend} = LLM.encode_messages("made-up", [])
    assert {:error, :unknown_backend} = LLM.encode_tools("made-up", [])

    assert {:error, :unknown_backend} =
             LLM.stream_chat("made-up", [%{role: "user", content: "hi"}], [], [], self())
  end

  test "backend_names/0 lists the supported conversation backends" do
    assert Enum.sort(LLM.backend_names()) == ["anthropic", "gemini", "ollama", "openai"]
  end

  test "default_model/1 reads each backend's configured default" do
    assert LLM.default_model("anthropic") == "claude-opus-4-8"
    assert LLM.default_model("ollama") == "qwen3"
    assert LLM.default_model("openai") == "gpt-4.1"
    assert LLM.default_model("gemini") == "gemini-3.5-flash"
  end

  test "backend_module/1 resolves the new openai and gemini backend names" do
    assert LLM.backend_module("openai") == {:ok, Equuleus.LLM.Backend.OpenAI}
    assert LLM.backend_module("gemini") == {:ok, Equuleus.LLM.Backend.Gemini}
  end

  @known_capabilities [:chat, :streaming, :embeddings, :tools]
  @known_field_types [:secret, :string, :select]

  test "every registered backend's config_spec/0 and capabilities/0 are sanely shaped" do
    for name <- LLM.backend_names() do
      {:ok, module} = LLM.backend_module(name)

      for field <- module.config_spec() do
        assert is_atom(field.key)
        assert field.type in @known_field_types
        assert is_binary(field.label)
        assert is_boolean(field.required)
      end

      capabilities = module.capabilities()
      assert capabilities -- @known_capabilities == []
      assert capabilities != []
    end
  end

  test "encode_messages/2 and encode_tools/2 delegate to the named backend" do
    history = [%{role: :user, content: "hi", content_blocks: []}]
    tool = %{name: "t", description: "d", parameters: %{"type" => "object"}}

    assert LLM.encode_messages("gemini", history) ==
             {:ok, [%{role: "user", parts: [%{text: "hi"}]}]}

    assert {:ok, [%{name: "t", input_schema: %{"type" => "object"}}]} =
             LLM.encode_tools("anthropic", [tool])
  end

  test "stream_chat/5 dispatches to the named backend" do
    Req.Test.stub(Equuleus.LLM.Backend.Ollama, fn conn ->
      Plug.Conn.send_resp(
        conn,
        200,
        Jason.encode!(%{message: %{role: "assistant", content: "hi"}, done: true})
      )
    end)

    assert {:ok, ref, _task_pid} =
             LLM.stream_chat("ollama", [%{role: "user", content: "hi"}], [], [], self())

    assert_receive {:llm_stream_end, ^ref, %{content: "hi"}}
  end
end
