defmodule Equuleus.LLMStubs do
  @moduledoc "`Req.Test` stubs for LLM backend HTTP calls shared across tests."

  @doc """
  Stubs Ollama's embeddings endpoint to return one `dimension`-long vector of
  `value` per input it receives.
  """
  def stub_ollama_embeddings(dimension \\ 768, value \\ 0.1) do
    Req.Test.stub(Equuleus.LLM.Backend.Ollama, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      %{"input" => input} = Jason.decode!(body)

      Req.Test.json(conn, %{
        "embeddings" => List.duplicate(List.duplicate(value, dimension), length(input))
      })
    end)
  end
end
