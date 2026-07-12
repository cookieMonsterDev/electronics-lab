defmodule Equuleus.LLM.Pricing do
  @moduledoc """
  Per-model USD pricing (per 1M tokens), for the token/cost estimate shown
  on `ChatLive`. Hardcoded rather than fetched live — Anthropic doesn't
  expose a pricing API — so this needs a manual update if rates change.
  Local (Ollama) models have no entry: running them costs your own
  hardware, not a per-token bill, so `cost/3` returns `nil` for them.
  """

  # $ per 1M tokens, verified current as of this app's Phase 5 (2026-07).
  @prices %{
    "claude-opus-4-8" => %{input: 5.00, output: 25.00}
  }

  @doc "USD cost for `input_tokens`/`output_tokens` on `model`, or `nil` if `model` isn't priced (e.g. a local Ollama model)."
  def cost(model, input_tokens, output_tokens) do
    case Map.fetch(@prices, model) do
      {:ok, %{input: input_rate, output: output_rate}} ->
        input_tokens / 1_000_000 * input_rate + output_tokens / 1_000_000 * output_rate

      :error ->
        nil
    end
  end
end
