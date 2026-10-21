defmodule EquuleusWeb.LLMErrorMessageTest do
  use ExUnit.Case, async: true

  alias EquuleusWeb.LLMErrorMessage

  test "formats Gemini-style nested error messages" do
    reason =
      {:http_error, 503,
       %{
         "error" => %{
           "code" => 503,
           "message" =>
             "This model is currently experiencing high demand. Spikes in demand are usually temporary. Please try again later.",
           "status" => "UNAVAILABLE"
         }
       }}

    assert LLMErrorMessage.format(reason) =~ "experiencing high demand"
    refute LLMErrorMessage.format(reason) =~ "http_error"
  end

  test "formats OpenAI-style nested error messages" do
    reason = {:http_error, 401, %{"error" => %{"message" => "invalid api key"}}}
    assert LLMErrorMessage.format(reason) == "invalid api key"
  end

  test "formats Ollama-style string error messages" do
    reason = {:http_error, 500, %{"error" => "model not found"}}
    assert LLMErrorMessage.format(reason) == "model not found"
  end

  test "falls back to HTTP status when the body has no message" do
    assert LLMErrorMessage.format({:http_error, 502, %{"foo" => "bar"}}) ==
             "The provider returned an error (HTTP 502). Please try again."
  end

  test "formats transport and atom errors" do
    assert LLMErrorMessage.format(:econnrefused) =~ "Couldn't reach"

    assert LLMErrorMessage.format(%Req.TransportError{reason: :timeout}) ==
             "The request timed out. Please try again."
  end

  test "formats Gemini array-wrapped error bodies" do
    reason =
      {:http_error, 400,
       [
         %{
           "error" => %{
             "message" =>
               "* GenerateContentRequest.tools[0].function_declarations[0].parameters.properties: should be non-empty for OBJECT type",
             "status" => "INVALID_ARGUMENT"
           }
         }
       ]}

    assert LLMErrorMessage.format(reason) =~ "should be non-empty for OBJECT type"
  end

  test "formats decode and exception errors" do
    assert LLMErrorMessage.format({:decode_error, %Jason.DecodeError{}}) =~ "Couldn't parse"
    assert LLMErrorMessage.format({:exception, %RuntimeError{message: "boom"}}) == "boom"
  end

  test "formats mid-stream provider errors from Anthropic and Ollama" do
    anthropic = %{
      "type" => "error",
      "error" => %{"type" => "overloaded_error", "message" => "Overloaded"}
    }

    assert LLMErrorMessage.format({:provider_error, anthropic}) == "Overloaded"

    assert LLMErrorMessage.format({:provider_error, %{"error" => "out of memory"}}) ==
             "out of memory"

    assert LLMErrorMessage.format({:provider_error, %{}}) =~ "mid-response"
  end
end
