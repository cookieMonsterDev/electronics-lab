defmodule Equuleus.HttpUtilsTest do
  use ExUnit.Case, async: true

  alias Equuleus.HttpUtils

  test "truncate_body/1 passes short binaries through unchanged" do
    assert HttpUtils.truncate_body("short body") == "short body"
  end

  test "truncate_body/1 truncates a large binary with a marker" do
    huge = String.duplicate("x", 10_000)
    truncated = HttpUtils.truncate_body(huge)

    assert byte_size(truncated) < byte_size(huge)
    assert truncated =~ "truncated"
    assert String.starts_with?(truncated, String.duplicate("x", 100))
  end

  test "truncate_body/1 passes non-binary bodies (e.g. decoded JSON) through unchanged" do
    body = %{"error" => "not found"}
    assert HttpUtils.truncate_body(body) == body
  end
end
