defmodule Equuleus.LLM.Backend do
  @moduledoc """
  Behaviour implemented by pluggable model backends (`Equuleus.LLM.Backend.Ollama`,
  `Equuleus.LLM.Backend.Anthropic`, ...).

  Every backend normalizes its provider's response into the same shape so the
  chat agent (`Equuleus.Chat.Agent`) can treat backends interchangeably.
  """

  @type message :: %{role: String.t(), content: String.t()}

  @type tool_call :: %{id: String.t() | nil, name: String.t(), input: map()}

  @type chat_response :: %{
          content: String.t() | nil,
          tool_calls: [tool_call()],
          stop_reason: :end_turn | :tool_use | :max_tokens | :pause_turn | :refusal | :error,
          input_tokens: non_neg_integer() | nil,
          output_tokens: non_neg_integer() | nil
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

  @doc "Embed a batch of texts, returning one vector per input in the same order."
  @callback embed(texts :: [String.t()], opts :: keyword()) ::
              {:ok, [[float()]]} | {:error, term()}

  @doc """
  The fields this backend needs configured (API keys, base URL, model
  names, ...), for a future generic settings UI to render a form from
  without per-provider code.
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
