defmodule Equuleus.LLM do
  @moduledoc """
  Dispatches to model backends. Anthropic has no embeddings endpoint (see
  `Equuleus.LLM.Backend.Anthropic`), so embeddings always route to a local
  backend — `Equuleus.LLM.Backend.Ollama` by default. Chat/streaming is
  picked per conversation instead (see `Equuleus.Chat.Conversation.backend`),
  so `chat/3` and `stream_chat/5` take the backend name explicitly.

  Configured under `config :equuleus, Equuleus.LLM` with `:embed_backend`.
  """

  @backends %{
    "anthropic" => Equuleus.LLM.Backend.Anthropic,
    "ollama" => Equuleus.LLM.Backend.Ollama,
    "openai" => Equuleus.LLM.Backend.OpenAI,
    "gemini" => Equuleus.LLM.Backend.Gemini
  }

  @doc "The conversation `:backend` values this app supports, e.g. for a picker UI."
  def backend_names, do: Map.keys(@backends)

  @doc "The backend a new conversation defaults to when none is chosen."
  def default_backend, do: "anthropic"

  @doc """
  Resolves a conversation's `:backend` field (a string or atom name) to its
  backend module, or `{:error, :unknown_backend}` if `name` isn't a
  registered backend (e.g. a stale/tampered value, or a conversation from a
  database that configured a backend this build doesn't have).
  """
  def backend_module(name) when is_binary(name) do
    case Map.fetch(@backends, name) do
      {:ok, module} -> {:ok, module}
      :error -> {:error, :unknown_backend}
    end
  end

  def backend_module(name) when is_atom(name), do: backend_module(Atom.to_string(name))

  @doc """
  The backend's configured default chat model, e.g. to seed a new
  conversation, or `nil` for an unknown backend.
  """
  def default_model(backend) do
    case backend_module(backend) do
      {:ok, module} ->
        Equuleus.Config.get(module, :default_model) || Equuleus.Config.get(module, :chat_model)

      {:error, :unknown_backend} ->
        nil
    end
  end

  @doc """
  Sends a non-streaming chat completion request through `backend`. Returns
  `{:error, :unknown_backend}` (without hitting the network) if `backend`
  isn't a registered backend name.
  """
  def chat(backend, messages, opts \\ []) do
    with {:ok, module} <- backend_module(backend) do
      module.chat(messages, opts)
    end
  end

  @doc """
  Streams a chat completion through `backend`, sending deltas to `pid`.
  Returns `{:error, :unknown_backend}` (without hitting the network) if
  `backend` isn't a registered backend name.
  """
  def stream_chat(backend, messages, tools, opts, pid) do
    with {:ok, module} <- backend_module(backend) do
      module.stream_chat(messages, tools, opts, pid)
    end
  end

  @doc "Embeds a batch of texts via the configured embedding backend."
  def embed(texts, opts \\ []) do
    embed_backend(opts).embed(texts, opts)
  end

  defp embed_backend(opts),
    do:
      Keyword.get(
        opts,
        :backend,
        Equuleus.Config.get(__MODULE__, :embed_backend, default_embed_backend())
      )

  defp default_embed_backend, do: Equuleus.LLM.Backend.Ollama
end
