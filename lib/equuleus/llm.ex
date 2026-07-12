defmodule Equuleus.LLM do
  @moduledoc """
  Dispatches to the configured model backend. Anthropic has no embeddings
  endpoint (see `Equuleus.LLM.Backend.Anthropic`), so embeddings always route
  to a local backend — `Equuleus.LLM.Backend.Ollama` by default.

  Chat/streaming dispatch (backend picked per conversation) is added in
  Phase 3 alongside `Equuleus.Chat.Agent`; this only covers `embed/2`, which
  `Equuleus.RAG` needs now.

  Configured under `config :equuleus, Equuleus.LLM` with `:embed_backend`.
  """

  @doc "Embeds a batch of texts via the configured embedding backend."
  def embed(texts, opts \\ []) do
    backend(opts).embed(texts, opts)
  end

  defp backend(opts),
    do: Keyword.get(opts, :backend, Keyword.get(config(), :embed_backend, default_backend()))

  defp default_backend, do: Equuleus.LLM.Backend.Ollama

  defp config, do: Application.get_env(:equuleus, __MODULE__, [])
end
