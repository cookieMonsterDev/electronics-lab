defmodule Equuleus.LLM.Pricing do
  @moduledoc """
  Per-model USD pricing (per 1M tokens), for the token/cost estimate shown
  on `ChatLive`. Hardcoded rather than fetched live — Anthropic doesn't
  expose a pricing API — so this needs a manual update if rates change.
  Local (Ollama) models have no entry: running them costs your own
  hardware, not a per-token bill, so `cost/3` returns `nil` for them.

  Backends fold prompt-cache reads/writes (Anthropic) into input tokens and
  thinking tokens (Gemini) into output tokens, so all usage is counted.
  Cache tokens are actually billed at different rates than plain input
  (reads cheaper, writes dearer), so pricing them at the input rate makes
  this an approximation rather than an exact bill.
  """

  # $ per 1M tokens, verified current as of 2026-07 (see each backend's
  # `config/runtime.exs` default model — these entries cover the OpenAI and
  # Gemini defaults; embedding models have no entry since `cost/3` only
  # prices input+output *chat* tokens).
  @prices %{
    "claude-opus-4-8" => %{input: 5.00, output: 25.00},
    "gpt-4.1" => %{input: 2.00, output: 8.00},
    "gemini-3.5-flash" => %{input: 1.50, output: 9.00}
  }

  @doc """
  USD cost for `input_tokens`/`output_tokens` on `model`, or `nil` if
  `model` isn't priced (e.g. a local Ollama model) or either token count
  is `nil` (a backend can legitimately omit usage — see
  `Equuleus.LLM.Backend.chat_response/0`).
  """
  @spec cost(String.t(), non_neg_integer() | nil, non_neg_integer() | nil) :: float() | nil
  def cost(_model, nil, _output_tokens), do: nil
  def cost(_model, _input_tokens, nil), do: nil

  def cost(model, input_tokens, output_tokens) do
    case Map.fetch(@prices, model) do
      {:ok, %{input: input_rate, output: output_rate}} ->
        input_tokens / 1_000_000 * input_rate + output_tokens / 1_000_000 * output_rate

      :error ->
        nil
    end
  end
end
