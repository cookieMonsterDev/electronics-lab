defmodule Equuleus.LLM.Backend do
  @moduledoc """
  Behaviour implemented by pluggable model backends (`Equuleus.LLM.Backend.Ollama`,
  `Equuleus.LLM.Backend.Anthropic`, ...).

  Every backend owns its provider's wire format in both directions: it
  encodes backend-neutral conversation history (`t:history_message/0`) and
  tool definitions (`t:tool_def/0`) into request payloads, and normalizes
  the provider's response into `t:chat_response/0`, so the chat agent
  (`Equuleus.Chat.Agent`) can treat backends interchangeably.
  """

  @typedoc """
  A provider-shaped message as sent on the wire — the output of
  `c:encode_messages/1` (e.g. `%{role: "user", content: "hi"}` for
  Anthropic/OpenAI/Ollama, `%{role: "user", parts: [...]}` for Gemini).
  """
  @type message :: map()

  @typedoc """
  One persisted conversation turn (an `Equuleus.Chat.Message` or a map of
  the same shape). `content_blocks` holds string-keyed maps: `"tool_use"`
  blocks on assistant turns (plus Anthropic `"thinking"` /
  `"redacted_thinking"` blocks, which other backends ignore) and a single
  `"tool_result"` block on `:tool` turns.
  """
  @type history_message :: %{
          required(:role) => :user | :assistant | :tool,
          required(:content) => String.t() | nil,
          required(:content_blocks) => [map()],
          optional(atom()) => term()
        }

  @typedoc "A backend-neutral tool definition (see `Equuleus.Chat.Tools.definitions/0`)."
  @type tool_def :: %{name: String.t(), description: String.t(), parameters: map()}

  @typedoc """
  A requested tool call. `:thought_signature` is Gemini's opaque
  `thoughtSignature` for the call, which must be replayed with it on later
  turns; other backends never set it and ignore it when encoding.
  """
  @type tool_call :: %{
          required(:id) => String.t() | nil,
          required(:name) => String.t(),
          required(:input) => map(),
          optional(:thought_signature) => String.t()
        }

  @typedoc """
  A normalized completion. `:thinking_blocks` carries Anthropic
  `"thinking"`/`"redacted_thinking"` blocks, signature included, that must
  be persisted and replayed unmodified on later turns of a tool-use loop;
  other backends always return `[]`.
  """
  @type chat_response :: %{
          required(:content) => String.t() | nil,
          required(:tool_calls) => [tool_call()],
          required(:stop_reason) =>
            :end_turn | :tool_use | :max_tokens | :pause_turn | :refusal | :error,
          required(:input_tokens) => non_neg_integer() | nil,
          required(:output_tokens) => non_neg_integer() | nil,
          required(:thinking_blocks) => [map()]
        }

  @typedoc """
  One field a backend needs configured, declarative enough for a generic
  settings form to render without per-provider code:

    * `:key` — the key this reads/writes under `config :equuleus, <backend
      module>, ...` (i.e. what `Equuleus.Config.get/3` looks up).
    * `:type` — how to render/handle the field: `:secret` (an API key —
      masked input, never echoed back), `:string` (plain text, e.g. a base
      URL or model name), or `:select` (a fixed list of choices — see
      `:options`). No current backend has a fixed model list worth
      hardcoding (providers add/retire models too often), so none use
      `:select` today, but the type exists for a backend that does.
    * `:label` — human-readable field label.
    * `:required` — whether the backend can't function without this set
      (`false` for fields that already have a working default, e.g. a
      `:base_url` pointed at the provider's public API).
    * `:options` — the fixed choice list, only present when `:type` is
      `:select`.
  """
  @type config_field :: %{
          required(:key) => atom(),
          required(:type) => :secret | :string | :select,
          required(:label) => String.t(),
          required(:required) => boolean(),
          optional(:options) => [String.t()]
        }

  @typedoc "What a backend can do, e.g. to filter a backend picker to only those supporting tools."
  @type capability :: :chat | :streaming | :embeddings | :tools

  @doc "Send a non-streaming chat completion request."
  @callback chat(messages :: [message()], opts :: keyword()) ::
              {:ok, chat_response()} | {:error, term()}

  @doc """
  Stream a chat completion, sending deltas to `pid`. Returns `{:ok, ref,
  task_pid}` — `ref` tags every `:llm_stream_*` message sent to `pid`
  during this stream, `task_pid` is the supervised task actually running
  the request, so a caller that gives up on the stream (e.g. a timeout)
  can cancel it via `Task.Supervisor.terminate_child/2`.
  """
  @callback stream_chat(
              messages :: [message()],
              tools :: [map()],
              opts :: keyword(),
              pid :: pid()
            ) :: {:ok, reference(), pid()} | {:error, term()}

  @doc "Encode persisted conversation history into this provider's wire messages."
  @callback encode_messages([history_message()]) :: [message()]

  @doc "Encode backend-neutral tool definitions into this provider's wire format."
  @callback encode_tools([tool_def()]) :: [map()]

  @doc "Embed a batch of texts, returning one vector per input in the same order."
  @callback embed(texts :: [String.t()], opts :: keyword()) ::
              {:ok, [[float()]]} | {:error, term()}

  @doc """
  The fields this backend needs configured (API keys, base URL, model
  names, …) so Settings can render a form from metadata.
  """
  @callback config_spec() :: [config_field()]

  @doc "What this backend supports, e.g. to grey out an unsupported option in a picker UI."
  @callback capabilities() :: [capability()]

  @doc """
  Makes one minimal, cheap request to verify the configured credentials/URL
  actually work — e.g. for a settings UI's "Test connection" button.
  `opts` is the same shape `chat/2`/`stream_chat/4` take (so a caller can
  test against an in-progress edit before saving it, via the same
  `:api_key`/`:base_url` overrides).
  """
  @callback test_connection(opts :: keyword()) :: {:ok, term()} | {:error, term()}
end
