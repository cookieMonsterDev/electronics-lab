defmodule Equuleus.LLM.StreamParserTest do
  use ExUnit.Case, async: true

  alias Equuleus.LLM.StreamParser

  describe "split_buffer/2" do
    test "splits complete units off the front, keeping the remainder unparsed" do
      assert StreamParser.split_buffer("a\n\nb\n\nc", "\n\n") == {["a", "b"], "c"}
    end

    test "returns the whole buffer as the remainder when the separator never appears" do
      assert StreamParser.split_buffer("still buffering", "\n\n") == {[], "still buffering"}
    end

    test "returns an empty remainder when the buffer ends exactly on a separator" do
      assert StreamParser.split_buffer("a\n\nb\n\n", "\n\n") == {["a", "b"], ""}
    end
  end

  describe "drain/1" do
    test "decodes a JSON async body" do
      assert StreamParser.drain(["{\"error\":", "\"boom\"}"]) == %{"error" => "boom"}
    end

    test "falls back to the raw concatenated string for a non-JSON body" do
      assert StreamParser.drain(["not", " json"]) == "not json"
    end

    test "truncates a large non-JSON body" do
      huge = String.duplicate("x", 3_000)
      drained = StreamParser.drain([huge])
      assert is_binary(drained)
      assert byte_size(drained) < byte_size(huge)
      assert String.ends_with?(drained, "... (truncated)")
    end
  end

  describe "extract_event_data/1 and DONE terminators" do
    test "extracts joined data: payloads" do
      assert StreamParser.extract_event_data("data: {\"a\":1}\n") == "{\"a\":1}"
    end
  end

  describe "process_sse_chunk/5" do
    # Regression: each chunk was CRLF-normalized on its own, so a `\r\n\r\n`
    # separator split as `\r\n\r` + `\n` never became `\n\n` and the two
    # events' JSON payloads were joined into one undecodable blob.
    test "splits events whose CRLF separator straddles two chunks" do
      apply_event = fn event, state, _pid, _ref -> Map.update!(state, :events, &[event | &1]) end
      ref = make_ref()

      state =
        Enum.reduce(
          ["data: {\"n\":1}\r\n\r", "\ndata: {\"n\":2}\r", "\n\r\n"],
          %{buffer: "", events: []},
          &StreamParser.process_sse_chunk(&1, &2, self(), ref, apply_event)
        )

      assert Enum.reverse(state.events) == [%{"n" => 1}, %{"n" => 2}]
      assert state.buffer == ""
    end
  end
end
