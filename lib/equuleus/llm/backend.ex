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
end
