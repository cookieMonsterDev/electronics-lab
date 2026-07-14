defmodule Equuleus.JasonDecimalTest do
  use ExUnit.Case, async: true

  test "Jason.encode!/1 encodes Decimal values as JSON strings" do
    assert Jason.encode!(Decimal.new("81615000000")) == "\"81615000000\""
  end

  test "Jason.encode!/1 encodes Decimal values nested in maps (tool-result shape)" do
    assert Jason.encode!(%{revenue: Decimal.new("81615000000.5")}) ==
             ~s({"revenue":"81615000000.5"})
  end
end
