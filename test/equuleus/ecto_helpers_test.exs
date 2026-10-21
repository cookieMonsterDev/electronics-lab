defmodule Equuleus.EctoHelpersTest do
  use ExUnit.Case, async: true

  alias Equuleus.EctoHelpers

  test "contains_pattern/1 escapes LIKE wildcards and the escape character" do
    assert EctoHelpers.contains_pattern("plain") == "%plain%"
    assert EctoHelpers.contains_pattern(~S"50%_a\b") == ~S"%50\%\_a\\b%"
  end

  describe "to_date/1" do
    test "parses a valid ISO-8601 date string" do
      assert EctoHelpers.to_date("2026-01-25") == ~D[2026-01-25]
    end

    test "returns nil for nil" do
      assert EctoHelpers.to_date(nil) == nil
    end

    test "returns nil for a malformed date string instead of raising" do
      assert EctoHelpers.to_date("not-a-date") == nil
      assert EctoHelpers.to_date("") == nil
    end
  end

  describe "insert_in_batches/5" do
    test "chunks rows and folds each batch's result with reduce_fun" do
      rows = for i <- 1..5, do: %{value: i}

      batches =
        EctoHelpers.insert_in_batches(
          rows,
          fn batch -> length(batch) end,
          fn batch_size, acc -> [batch_size | acc] end,
          [],
          2
        )

      assert Enum.sort(batches) == [1, 2, 2]
    end

    test "stamps inserted_at/updated_at on every row before calling insert_fun" do
      rows = [%{value: 1}]

      EctoHelpers.insert_in_batches(
        rows,
        fn [row] ->
          assert %NaiveDateTime{} = row.inserted_at
          assert row.inserted_at == row.updated_at
          :ok
        end,
        fn _result, acc -> acc end,
        :ok
      )
    end

    test "returns acc0 without calling insert_fun for an empty row list" do
      insert_fun = fn _batch -> flunk("should not be called") end
      reduce_fun = fn _result, acc -> acc end

      assert EctoHelpers.insert_in_batches([], insert_fun, reduce_fun, :untouched) == :untouched
    end
  end
end
