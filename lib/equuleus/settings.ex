defmodule Equuleus.Settings do
  @moduledoc """
  Generic DB-backed key/value settings store, checked ahead of
  `Application` config in `Equuleus.Config.get/3`.

  ## API

  `get/2` / `put/2` store JSON-encodable terms under a key. `get_secret/2`
  / `put_secret/2` encrypt at rest via `Equuleus.Vault` — a second schema
  over the same `settings` table (see `SecretSetting`). A given key must
  only ever use one pair, never both.

  ## Cache

  Reads are cached in a supervised ETS table (`Equuleus.Settings.Cache`),
  populated lazily. Puts write through to SQLite and update the cache so
  the next get sees the new value with no stale window. Cache entries
  distinguish "found" from "not set" so a stored `nil` isn't confused with
  a miss. Only confirmed DB lookups are cached — transient read failures
  return `:not_found` without poisoning the cache.

  ## Resilience

  Any read error (table not migrated, no sandbox checkout, Persistence
  mid-restart) is treated as "no override" and falls back to `default`,
  so `Config.get/3` can always check Settings without requiring a DB.
  """

  alias Equuleus.Repo
  alias Equuleus.Settings.{Cache, SecretSetting, Setting}

  @doc """
  Fetches `key`'s value, decoded from its stored JSON, or `default` when
  unset.
  """
  @spec get(atom() | String.t(), term()) :: term()
  def get(key, default \\ nil) do
    case fetch(Setting, key) do
      {:ok, value} -> value
      :not_found -> default
    end
  end

  @doc """
  Stores `value` (any JSON-encodable term) under `key`, upserting and
  updating the cache immediately.
  """
  @spec put(atom() | String.t(), term()) :: :ok
  def put(key, value) do
    write(Setting, key, value)
  end

  @doc """
  Like `get/2`, but for a value stored encrypted at rest via
  `Equuleus.Vault`.
  """
  @spec get_secret(atom() | String.t(), term()) :: term()
  def get_secret(key, default \\ nil) do
    case fetch(SecretSetting, key) do
      {:ok, value} -> value
      :not_found -> default
    end
  end

  @doc """
  Like `put/2`, but encrypts `value` at rest via `Equuleus.Vault`.
  """
  @spec put_secret(atom() | String.t(), term()) :: :ok
  def put_secret(key, value) do
    write(SecretSetting, key, value)
  end

  @doc """
  Erases every cached read. Cache keys have no database path in them, so a
  `get`/`get_secret` cached before `Equuleus.Database.switch_to/1` rebinds
  `Equuleus.Repo` to a different file would otherwise keep serving the
  previous database's values (including decrypted secrets) until each key
  happens to be overwritten. Call this once the new database is live.
  """
  @spec clear_cache() :: :ok
  def clear_cache do
    Cache.clear()
  end

  defp fetch(schema, key) do
    key = to_string(key)
    cache_key = cache_key(schema, key)

    case Cache.lookup(cache_key) do
      {:ok, cached} ->
        cached

      :miss ->
        case fetch_from_db(schema, key) do
          {:ok, result} ->
            Cache.put(cache_key, result)
            result

          :not_found ->
            # Transient DB/decode failures — do not cache.
            :not_found
        end
    end
  end

  # Returns `{:ok, cached_result}` for confirmed lookups (`{:ok, value}` or
  # `:not_found`), or bare `:not_found` when the read raised — callers must
  # not cache the latter.
  defp fetch_from_db(schema, key) do
    case Repo.get_by(schema, key: key) do
      nil -> {:ok, :not_found}
      row -> {:ok, {:ok, Jason.decode!(row.value)}}
    end
  rescue
    # The settings store is a best-effort override layer ahead of
    # `Application` config (see moduledoc) — any DB-access failure (no
    # sandbox connection checked out, table not migrated yet, persistence
    # subtree mid-restart) is treated as "no override", not a crash.
    _exception -> :not_found
  end

  defp write(schema, key, value) do
    key = to_string(key)
    json = Jason.encode!(value)

    schema.__struct__()
    |> schema.changeset(%{key: key, value: json})
    |> Repo.insert!(
      on_conflict: {:replace, [:value, :updated_at]},
      conflict_target: :key
    )

    Cache.put(cache_key(schema, key), {:ok, value})

    :ok
  end

  defp cache_key(schema, key), do: {schema, key}
end
