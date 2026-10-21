defmodule EquuleusWeb.LiveHelpers do
  @moduledoc """
  Small helpers shared by list/settings LiveViews (sort URL params,
  changeset flash copy, presence checks, timestamps, per-row PubSub
  bookkeeping for streamed lists, `start_async` results).
  """

  alias Phoenix.Component
  alias Phoenix.LiveView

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

  @doc """
  Normalises a `handle_async/3` result: `{:ok, result}` unwraps to `result`
  and `{:exit, reason}` becomes `{:error, reason}`. Not imported into views
  because it would clash with `Phoenix.Component.async_result/1`.
  """
  @spec async_result({:ok, term()} | {:exit, term()}) :: term()
  def async_result({:ok, result}), do: result
  def async_result({:exit, reason}), do: {:error, reason}

  @doc """
  Moves per-row PubSub subscriptions from the ids stored under `ids_key` to
  `new_ids` (only while connected) and stores `new_ids` under `ids_key`.
  """
  @spec sync_row_subscriptions(
          LiveView.Socket.t(),
          atom(),
          MapSet.t(),
          (term() -> term()),
          (term() -> term())
        ) :: LiveView.Socket.t()
  def sync_row_subscriptions(socket, ids_key, new_ids, subscribe, unsubscribe) do
    if LiveView.connected?(socket) do
      old_ids = socket.assigns[ids_key]
      Enum.each(MapSet.difference(old_ids, new_ids), unsubscribe)
      Enum.each(MapSet.difference(new_ids, old_ids), subscribe)
    end

    Component.assign(socket, ids_key, new_ids)
  end

  @doc """
  Handles a per-row PubSub broadcast for `id`: ignored unless `id` is still in
  the subscribed set under `opts[:ids_key]`; otherwise the row is re-fetched
  with `fetch` (a `nil` result means it was deleted elsewhere and is ignored)
  and passed to `refresh` (usually a wrapper around `refresh_stream_row/3`).
  """
  @spec refresh_subscribed_row(
          LiveView.Socket.t(),
          atom(),
          term(),
          (term() -> struct() | nil),
          (LiveView.Socket.t(), struct() -> LiveView.Socket.t())
        ) :: LiveView.Socket.t()
  def refresh_subscribed_row(socket, ids_key, id, fetch, refresh) do
    with true <- MapSet.member?(socket.assigns[ids_key], id),
         %{} = item <- fetch.(id) do
      refresh.(socket, item)
    else
      _ -> socket
    end
  end

  @doc """
  Updates `item` in a streamed list when it still matches the current filter
  (`visible?: true`); otherwise unsubscribes from its broadcasts, drops it from
  the subscribed-id set, decrements the row count and deletes it from the stream.

  Options (all required): `:stream`, `:count_key`, `:ids_key`, `:visible?`,
  `:unsubscribe`.
  """
  @spec refresh_stream_row(LiveView.Socket.t(), struct(), keyword()) :: LiveView.Socket.t()
  def refresh_stream_row(socket, item, opts) do
    stream = Keyword.fetch!(opts, :stream)

    if Keyword.fetch!(opts, :visible?) do
      LiveView.stream_insert(socket, stream, item)
    else
      count_key = Keyword.fetch!(opts, :count_key)
      ids_key = Keyword.fetch!(opts, :ids_key)
      Keyword.fetch!(opts, :unsubscribe).(item.id)

      socket
      |> Component.assign(count_key, socket.assigns[count_key] - 1)
      |> Component.assign(ids_key, MapSet.delete(socket.assigns[ids_key], item.id))
      |> LiveView.stream_delete(stream, item)
    end
  end
end
