defmodule Equuleus.Settings do
  @moduledoc """
  Generic, DB-backed key/value settings store — the "Phase 3" layer
  `docs/improvement-plan.md` describes as sitting ahead of `Application`
  config in `Equuleus.Config.get/3`.

  ## API

  `get/2` / `put/2` read and write arbitrary JSON-encodable terms (string,
  number, bool, map, list) under a `key` (atom or string; stored/cached as
  a string). `get_secret/2` / `put_secret/2` are the same contract, but the
  value is encrypted at rest via `Equuleus.Vault` — see
  `Equuleus.Settings.SecretSetting` for why that's a second schema over the
  same `settings` table rather than a per-row flag, and why a given `key`
  must only ever be used with one pair (`get`/`put` *or*
  `get_secret`/`put_secret`), never both.

  ## Cache

  Reads are cached in `:persistent_term`, populated lazily per key on first
  `get`/`get_secret` (no whole-table warm-up, no app-boot step). `put`/
  `put_secret` write through to SQLite and then update the cache directly
  with the new value — not merely invalidate-and-let-the-next-read-repopulate
  — so a `put/2` followed immediately by a `get/2` in the same process (or
  any other process) is guaranteed to observe the new value with no stale
  window.

  Cache entries distinguish "found value" from "not set", so a lookup that
  misses doesn't get confused with a lookup that legitimately stored `nil`,
  and callers passing different `default`s to repeated `get/2` calls for an
  unset key each get their own default rather than whatever the first
  caller happened to pass.

  ## Resilience

  Lookups treat the settings store as a best-effort override layer: any
  error while reading from the database (table not yet migrated, no
  sandbox connection checked out in a test process, `Equuleus.Persistence`
  mid-restart during a future DB-switch — see `docs/improvement-plan.md`,
  4.2) is caught and treated the same as "no override set", falling back to
  `default`. This is what lets `Equuleus.Config.get/3` unconditionally check
  `Equuleus.Settings` ahead of `Application` config without every existing
  caller (including ones running in bare `ExUnit.Case` tests with no DB
  sandbox checkout) suddenly needing database access.
  """

  alias Equuleus.Repo
  alias Equuleus.Settings.{SecretSetting, Setting}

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

  defp fetch(schema, key) do
    key = to_string(key)
    cache_key = cache_key(schema, key)

    case :persistent_term.get(cache_key, :__equuleus_settings_uncached__) do
      :__equuleus_settings_uncached__ ->
        result = fetch_from_db(schema, key)
        :persistent_term.put(cache_key, result)
        result

      cached ->
        cached
    end
  end

  defp fetch_from_db(schema, key) do
    case Repo.get_by(schema, key: key) do
      nil -> :not_found
      row -> {:ok, Jason.decode!(row.value)}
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

    :persistent_term.put(cache_key(schema, key), {:ok, value})

    :ok
  end

  defp cache_key(schema, key), do: {__MODULE__, schema, key}
end
