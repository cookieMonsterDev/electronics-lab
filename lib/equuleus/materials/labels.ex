defmodule Equuleus.Materials.Labels do
  @moduledoc """
  Display labels and status badge tones for materials — shared by the
  materials list and show LiveViews.
  """

  @doc "Human label for a material kind atom."
  @spec kind_label(atom() | String.t()) :: String.t()
  def kind_label(:book), do: "Book"
  def kind_label(:article), do: "Article"
  def kind_label(:note), do: "Note"
  def kind_label(:url), do: "URL"
  def kind_label(other) when is_atom(other), do: other |> Atom.to_string() |> String.capitalize()
  def kind_label(other) when is_binary(other), do: String.capitalize(other)

  @doc "Status-badge tone for a material ingest status."
  @spec status_tone(atom()) :: :ghost | :info | :success | :error
  def status_tone(:pending), do: :ghost
  def status_tone(:processing), do: :info
  def status_tone(:ready), do: :success
  def status_tone(:error), do: :error
  def status_tone(_), do: :ghost
end
