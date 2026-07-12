defmodule Equuleus.LLM.PricingTest do
  use ExUnit.Case, async: true

  alias Equuleus.LLM.Pricing

  test "cost/3 computes USD cost from per-1M input/output rates for a priced model" do
    assert_in_delta Pricing.cost("claude-opus-4-8", 1_000_000, 1_000_000), 30.00, 0.0001
    assert_in_delta Pricing.cost("claude-opus-4-8", 100_000, 20_000), 1.0, 0.0001
  end

  test "cost/3 returns nil for an unpriced (local) model" do
    assert Pricing.cost("qwen3", 100, 100) == nil
  end
end
