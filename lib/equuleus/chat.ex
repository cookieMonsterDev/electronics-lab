defmodule Equuleus.Chat do
  @moduledoc """
  Conversations and messages for the chat UI. Message history round-trips
  through `Equuleus.Chat.Agent`, which has each LLM backend encode these DB
  rows into its wire format.
  """

  import Ecto.Query, warn: false

  alias Equuleus.Chat.Conversation
  alias Equuleus.Chat.Message
  alias Equuleus.Chat.MessageAttachment
  alias Equuleus.Chat.PromptPreset
  alias Equuleus.Chat.RunTracker
  alias Equuleus.LLM
  alias Equuleus.RAG
  alias Equuleus.Repo
  alias Equuleus.Settings

  @pubsub Equuleus.PubSub

  # Remembered across primary-nav hops so Chat → Companies → Chat restores
  # the open thread instead of landing on the empty composer.
  @last_conversation_key "last_conversation_id"

  @doc "Lists conversations, most recently active first."
  def list_conversations do
    # updated_at has second-level precision, so ties (two conversations
    # touched in the same second) fall back to id — otherwise their order
    # would depend on SQLite's arbitrary tie-breaking.
    Conversation |> order_by([c], desc: c.updated_at, desc: c.id) |> Repo.all()
  end

  @doc """
  Fetches a conversation by id, or `nil` if it doesn't exist — call sites
  are driven by a client-supplied id (e.g. a LiveView event's `"id"`
  param, or a URL path segment) where a stale/deleted id (common with two
  tabs open) must be handled gracefully rather than crash the process.
  """
  @spec get_conversation(String.t() | integer()) :: Conversation.t() | nil
  def get_conversation(id), do: Repo.get(Conversation, id)

  @doc "Persists the conversation the chat UI should reopen after leaving Chat."
  def remember_conversation(id) when is_integer(id) do
    Settings.put(@last_conversation_key, id)
  end

  @doc "Clears the remembered conversation (e.g. New chat / empty composer)."
  def clear_remembered_conversation do
    Settings.put(@last_conversation_key, nil)
  end

  @doc """
  Returns the remembered conversation id when it still exists, otherwise
  `nil` (missing, deleted, or never set).
  """
  def remembered_conversation_id do
    case Settings.get(@last_conversation_key) do
      id when is_integer(id) ->
        if Repo.exists?(from(c in Conversation, where: c.id == ^id)), do: id

      _ ->
        nil
    end
  end

  @doc "Builds a changeset for form rendering."
  def change_conversation(%Conversation{} = conversation \\ %Conversation{}, attrs \\ %{}) do
    Conversation.changeset(conversation, attrs)
  end

  @doc """
  Creates a conversation, defaulting `:title` when not given, and `:model`
  to the *requested* backend's default when not given — passing only
  `:backend` (e.g. `%{backend: "ollama"}`) still gets that backend's own
  default model, not whatever `Equuleus.LLM.default_backend/0` resolves to.
  """
  def create_conversation(attrs \\ %{}) do
    backend = Map.get(attrs, :backend, LLM.default_backend())
    defaults = %{title: "New conversation", backend: backend, model: default_model_for(backend)}

    %Conversation{}
    |> Conversation.changeset(Map.merge(defaults, attrs))
    |> Repo.insert()
  end

  # An unrecognized backend has no default model to look up — leave it nil
  # (validate_required/validate_inclusion on the changeset reports it, same
  # as any other invalid attrs, rather than raising here).
  defp default_model_for(backend) do
    if backend in LLM.backend_names(), do: LLM.default_model(backend)
  end

  def update_conversation(%Conversation{} = conversation, attrs) do
    conversation |> Conversation.changeset(attrs) |> Repo.update()
  end

  @doc """
  Cancels any in-flight agent run, deletes the conversation's chat-upload
  RAG documents (`documents.source_id` is not a real foreign key, so the
  message cascade doesn't reach them), then deletes the conversation.
  """
  def delete_conversation(%Conversation{} = conversation) do
    _ = RunTracker.cancel(conversation.id)

    Message
    |> where([m], m.conversation_id == ^conversation.id and m.role == :user)
    |> select([m], m.id)
    |> Repo.all()
    |> Enum.each(&RAG.delete_source_document(:chat_upload, &1))

    Repo.delete(conversation)
  end

  @doc "PubSub topic for an in-flight agent run on `conversation_id`."
  def agent_topic(conversation_id), do: "chat_agent:#{conversation_id}"

  def subscribe_agent(conversation_id),
    do: Phoenix.PubSub.subscribe(@pubsub, agent_topic(conversation_id))

  def unsubscribe_agent(conversation_id),
    do: Phoenix.PubSub.unsubscribe(@pubsub, agent_topic(conversation_id))

  def broadcast_agent(conversation_id, message),
    do: Phoenix.PubSub.broadcast(@pubsub, agent_topic(conversation_id), message)

  @doc "Returns the active agent run for `conversation_id`, or `nil`."
  @spec active_agent_run(integer()) :: RunTracker.run() | nil
  def active_agent_run(conversation_id), do: RunTracker.get(conversation_id)

  @doc "Cancels an in-flight agent run for `conversation_id`, if any."
  @spec cancel_agent_run(integer()) :: :ok | {:ok, reference()}
  def cancel_agent_run(conversation_id), do: RunTracker.cancel(conversation_id)

  @doc "Cancels every in-flight agent run — used before a database switch and in test cleanup."
  @spec cancel_all_agent_runs() :: :ok
  def cancel_all_agent_runs, do: RunTracker.cancel_all()

  @doc "Bumps a conversation's `updated_at` so it sorts to the top of the sidebar."
  def touch_conversation(%Conversation{id: id}) do
    now = NaiveDateTime.truncate(NaiveDateTime.utc_now(), :second)
    Repo.update_all(from(c in Conversation, where: c.id == ^id), set: [updated_at: now])
  end

  @doc """
  Builds a source-index => `%{title, url}` map from every search tool
  result in `messages` (`search_knowledge_base` / `search_materials`
  return `%{sources: [%{source: N, title:, url:}]}`).
  """
  @spec collect_citations([Message.t() | map()]) :: %{optional(integer()) => map()}
  def collect_citations(messages) when is_list(messages) do
    messages
    |> Enum.filter(&(&1.role == :tool))
    |> Enum.reduce(%{}, fn message, acc ->
      Enum.reduce(message.content_blocks || [], acc, &merge_citation_block/2)
    end)
  end

  defp merge_citation_block(block, acc) do
    case block["content"] && Jason.decode(block["content"]) do
      {:ok, %{"sources" => sources}} when is_list(sources) ->
        Enum.reduce(sources, acc, fn source, acc2 ->
          Map.put(acc2, source["source"], %{title: source["title"], url: source["url"]})
        end)

      _ ->
        acc
    end
  end

  @doc "Lists a conversation's messages in turn order."
  def list_messages(conversation_id) do
    Message
    |> where([m], m.conversation_id == ^conversation_id)
    |> order_by([m], asc: m.inserted_at, asc: m.id)
    |> Repo.all()
  end

  @doc "Appends a message to a conversation."
  def create_message(conversation_id, attrs) do
    %Message{}
    |> Message.changeset(Map.put(attrs, :conversation_id, conversation_id))
    |> Repo.insert()
  end

  @doc """
  Links a `:chat_upload` document (see `Equuleus.RAG.ingest_chat_upload/4`)
  to the message its file was attached to.
  """
  def create_attachment(message_id, document_id, filename, mime_type \\ nil) do
    %MessageAttachment{}
    |> MessageAttachment.changeset(%{
      message_id: message_id,
      document_id: document_id,
      filename: filename,
      mime_type: mime_type
    })
    |> Repo.insert()
  end

  @doc "Lists prompt presets, alphabetically by name."
  def list_prompt_presets do
    PromptPreset |> order_by([p], asc: p.name) |> Repo.all()
  end

  @doc """
  Fetches a prompt preset by id, or `nil` if it doesn't exist — call sites
  are driven by a client-supplied id (e.g. a LiveView event's `"id"`
  param) where a stale/deleted id (common with two tabs open) must be
  handled gracefully rather than crash the process.
  """
  @spec get_prompt_preset(String.t() | integer()) :: PromptPreset.t() | nil
  def get_prompt_preset(id), do: Repo.get(PromptPreset, id)

  @doc "Builds a changeset for form rendering."
  def change_prompt_preset(%PromptPreset{} = prompt_preset \\ %PromptPreset{}, attrs \\ %{}) do
    PromptPreset.changeset(prompt_preset, attrs)
  end

  def create_prompt_preset(attrs \\ %{}) do
    %PromptPreset{} |> PromptPreset.changeset(attrs) |> Repo.insert()
  end

  def update_prompt_preset(%PromptPreset{} = prompt_preset, attrs) do
    prompt_preset |> PromptPreset.changeset(attrs) |> Repo.update()
  end

  def delete_prompt_preset(%PromptPreset{} = prompt_preset), do: Repo.delete(prompt_preset)

  @doc "Returns the prompt preset marked default, or nil if none is."
  def default_prompt_preset, do: Repo.get_by(PromptPreset, is_default: true)

  @doc """
  Marks `prompt_preset` as the default, atomically unsetting any other
  default first — the `prompt_presets_only_one_default` partial unique
  index backs this at the DB level too, so a crash mid-transaction can't
  leave two rows marked default.
  """
  def set_default_prompt_preset(%PromptPreset{id: id}) do
    Repo.transaction(fn ->
      from(p in PromptPreset, where: p.is_default == true and p.id != ^id)
      |> Repo.update_all(set: [is_default: false])

      # Deliberately `update_all` rather than a changeset built from the
      # caller's (possibly stale) struct: if that struct's `is_default` was
      # already `true` in memory, a changeset diff against it sees "no
      # change" and skips the UPDATE entirely — silently leaving the row
      # however the `update_all` above just left it in the DB.
      case from(p in PromptPreset, where: p.id == ^id)
           |> Repo.update_all(set: [is_default: true]) do
        {1, _} -> Repo.get!(PromptPreset, id)
        {0, _} -> Repo.rollback(:not_found)
      end
    end)
  end
end
