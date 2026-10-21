defmodule Equuleus.LLM do
  @moduledoc """
  Dispatches to model backends. Anthropic has no embeddings endpoint (see
  `Equuleus.LLM.Backend.Anthropic`), so embeddings always route to a local
  backend — `Equuleus.LLM.Backend.Ollama` by default. Chat/streaming is
  picked per conversation instead (see `Equuleus.Chat.Conversation.backend`),
  so `stream_chat/5` and the `encode_*` functions take the backend name
  explicitly.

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

  @doc """
  The backend a new conversation defaults to when none is chosen.

  Reads through `Equuleus.Config.get/3` (i.e. `Equuleus.Settings` ahead of
  `Application` config, same as everything else), so a Settings UI can
  change this by writing
  `Equuleus.Settings.put(Equuleus.Config.settings_key(__MODULE__, :default_backend), name)`
  — see `EquuleusWeb.SettingsLive`'s active-chat-backend picker. A stale
  override (e.g. naming a backend this build no longer registers) falls
  back to `"anthropic"` rather than being handed to a caller unchecked.
  """
  def default_backend do
    case Equuleus.Config.get(__MODULE__, :default_backend, "anthropic") do
      name when is_binary(name) ->
        if name in backend_names(), do: name, else: "anthropic"

      _stale ->
        "anthropic"
    end
  end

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
        Equuleus.Config.get(module, :chat_model) || Equuleus.Config.get(module, :default_model)

      {:error, :unknown_backend} ->
        nil
    end
  end

  @doc """
  Encodes persisted conversation history into `backend`'s wire messages
  (see `c:Equuleus.LLM.Backend.encode_messages/1`).
  """
  @spec encode_messages(String.t() | atom(), [Equuleus.LLM.Backend.history_message()]) ::
          {:ok, [Equuleus.LLM.Backend.message()]} | {:error, :unknown_backend}
  def encode_messages(backend, messages) do
    with {:ok, module} <- backend_module(backend) do
      {:ok, module.encode_messages(messages)}
    end
  end

  @doc """
  Encodes backend-neutral tool definitions into `backend`'s wire format
  (see `c:Equuleus.LLM.Backend.encode_tools/1`).
  """
  @spec encode_tools(String.t() | atom(), [Equuleus.LLM.Backend.tool_def()]) ::
          {:ok, [map()]} | {:error, :unknown_backend}
  def encode_tools(backend, tools) do
    with {:ok, module} <- backend_module(backend) do
      {:ok, module.encode_tools(tools)}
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

  @doc """
  The name of the currently configured embedding backend (e.g. to
  preselect a Settings picker), always a `backend_names/0` string — even
  when nothing has ever overridden `:embed_backend` and the underlying
  `Application` config default is still the bare `Equuleus.LLM.Backend.Ollama`
  module.
  """
  def embed_backend_name do
    case Equuleus.Config.get(__MODULE__, :embed_backend, default_embed_backend()) do
      name when is_binary(name) -> name
      module when is_atom(module) -> reverse_backend_lookup(module)
    end
  end

  defp reverse_backend_lookup(module) do
    Enum.find_value(@backends, "ollama", fn {name, mod} -> mod == module and name end)
  end

  # `opts[:backend]` (an explicit module, e.g. in tests — see
  # `Equuleus.LLMTest`) always wins over the configured default. Absent
  # that, `:embed_backend` is resolved through `Equuleus.Config.get/3`
  # (`Equuleus.Settings` ahead of `Application` config): a Settings UI
  # writes a plain backend name string there (see `embed_backend_name/0`
  # and `EquuleusWeb.SettingsLive`), while the `Application` config default
  # (config/runtime.exs) is still a bare module — both are handled here.
  defp embed_backend(opts) do
    case Keyword.fetch(opts, :backend) do
      {:ok, backend} -> backend
      :error -> configured_embed_backend()
    end
  end

  defp configured_embed_backend do
    case Equuleus.Config.get(__MODULE__, :embed_backend, default_embed_backend()) do
      name when is_binary(name) ->
        case backend_module(name) do
          {:ok, module} -> module
          {:error, :unknown_backend} -> default_embed_backend()
        end

      module when is_atom(module) ->
        module
    end
  end

  defp default_embed_backend, do: Equuleus.LLM.Backend.Ollama
end
