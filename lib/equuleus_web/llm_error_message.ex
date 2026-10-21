defmodule EquuleusWeb.LLMErrorMessage do
  @moduledoc """
  Turns LLM backend / agent error reasons into short, user-facing text.

  Providers return different JSON shapes (`error` as a string, nested
  `%{"message" => ...}`, etc.); this normalizes them so Settings, Onboarding,
  and Chat never `inspect/1` raw tuples into the UI.
  """

  @spec format(term()) :: String.t()
  def format({:http_error, status, body}) do
    case extract_message(body) do
      nil -> "The provider returned an error (HTTP #{status}). Please try again."
      message -> message
    end
  end

  def format(%Req.TransportError{reason: reason}), do: format(reason)

  def format(:econnrefused),
    do: "Couldn't reach the model server. Check that it's running and try again."

  def format(:timeout),
    do: "The request timed out. Please try again."

  def format(:nxdomain),
    do: "Couldn't resolve the provider host. Check the base URL."

  def format({:decode_error, _reason}),
    do: "Couldn't parse the model's stream response. Please try again."

  def format({:provider_error, body}),
    do: extract_message(body) || "The provider reported an error mid-response. Please try again."

  def format({:error, reason}), do: format(reason)

  def format({:exception, exception}) when is_exception(exception),
    do: Exception.message(exception)

  def format(%{message: message}) when is_binary(message), do: message
  def format(%{"error" => _} = body), do: extract_message(body) || fallback()
  def format(%{"message" => message}) when is_binary(message), do: message
  def format(reason) when is_binary(reason), do: reason
  def format(reason) when is_atom(reason), do: humanize_atom(reason)
  def format(_reason), do: fallback()

  defp extract_message([first | _rest]), do: extract_message(first)

  defp extract_message(%{"error" => %{"message" => message}}) when is_binary(message),
    do: message

  defp extract_message(%{"error" => message}) when is_binary(message), do: message

  defp extract_message(%{"message" => message}) when is_binary(message), do: message

  defp extract_message(%{message: message}) when is_binary(message), do: message

  defp extract_message(_), do: nil

  defp humanize_atom(atom) do
    atom
    |> Atom.to_string()
    |> String.replace("_", " ")
    |> String.capitalize()
  end

  defp fallback, do: "Something went wrong. Please try again."
end
