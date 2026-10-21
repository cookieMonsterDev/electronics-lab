defmodule EquuleusWeb.LiveHelpers do
  @moduledoc """
  Small helpers shared by list/settings LiveViews (sort URL params,
  changeset flash copy, presence checks, timestamps).
  """

  @doc "Trims a blank-ish string to `nil`; otherwise returns the trimmed value."
  @spec presence(term()) :: String.t() | nil
  def presence(nil), do: nil
  def presence(""), do: nil
  def presence(value) when is_binary(value), do: String.trim(value)
  def presence(value), do: value

  @doc "Flattens changeset errors into a single flash-friendly sentence."
  @spec error_summary(Ecto.Changeset.t()) :: String.t()
  def error_summary(%Ecto.Changeset{} = changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {msg, opts} ->
      Enum.reduce(opts, msg, fn {key, value}, acc ->
        String.replace(acc, "%{#{key}}", to_string(value))
      end)
    end)
    |> Enum.map_join(", ", fn {field, msgs} -> "#{field} #{Enum.join(msgs, ", ")}" end)
  end

  @doc """
  Returns a sort-direction glyph for a column header, or `\"\"` when that
  column is not the active sort.
  """
  @spec sort_indicator(atom(), atom(), atom()) :: String.t()
  def sort_indicator(sort_by, sort_dir, field) do
    cond do
      sort_by != field -> ""
      sort_dir == :asc -> "▲"
      true -> "▼"
    end
  end

  @doc "Parses a URL sort direction into `:asc` or `:desc` (default `:desc`)."
  @spec parse_sort_dir(String.t() | nil, atom()) :: :asc | :desc
  def parse_sort_dir(value, default \\ :desc)
  def parse_sort_dir("asc", _default), do: :asc
  def parse_sort_dir("desc", _default), do: :desc
  def parse_sort_dir(_other, default) when default in [:asc, :desc], do: default

  @doc "Formats a stored (UTC) timestamp for display, e.g. `2024-05-01 14:30 UTC`."
  @spec format_timestamp(DateTime.t() | NaiveDateTime.t() | nil) :: String.t() | nil
  def format_timestamp(nil), do: nil
  def format_timestamp(timestamp), do: Calendar.strftime(timestamp, "%Y-%m-%d %H:%M UTC")
end
