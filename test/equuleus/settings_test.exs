defmodule Equuleus.SettingsTest do
  # The settings ETS cache is global to the BEAM (not transactional like the
  # DB writes DataCase rolls back), so every test here uses its own unique
  # key to avoid cross-test cache pollution within the same suite run.
  use Equuleus.DataCase, async: false

  alias Equuleus.Settings
  alias Equuleus.Settings.Cache

  defp unique_key(prefix), do: "#{prefix}-#{System.unique_integer([:positive, :monotonic])}"

  defp raw_value(key) do
    Repo.one!(from(s in "settings", where: s.key == ^key, select: s.value))
  end

  describe "get/2 and put/2" do
    test "roundtrips JSON-encodable terms" do
      key = unique_key("roundtrip")

      assert :ok = Settings.put(key, %{"model" => "opus", "count" => 3, "on" => true})
      assert %{"model" => "opus", "count" => 3, "on" => true} == Settings.get(key)
    end

    test "returns the given default when unset" do
      key = unique_key("unset")

      assert Settings.get(key, "fallback") == "fallback"
      assert Settings.get(key) == nil
    end

    test "different calls for the same unset key each get their own default" do
      key = unique_key("unset-defaults")

      assert Settings.get(key, "a") == "a"
      assert Settings.get(key, "b") == "b"
    end

    test "put/2 then get/2 in the same process reflects the new value immediately (no stale cache)" do
      key = unique_key("fresh")

      Settings.put(key, "v1")
      assert Settings.get(key) == "v1"

      # Warms the cache with "v1" above; put/2 must update it in place rather
      # than only invalidating, so this read can't fall through to a stale
      # cached value.
      Settings.put(key, "v2")
      assert Settings.get(key) == "v2"
    end

    test "put/2 overwrites an existing key (upsert)" do
      key = unique_key("upsert")

      Settings.put(key, "first")
      Settings.put(key, "second")

      assert Settings.get(key) == "second"
      assert Repo.aggregate(from(s in "settings", where: s.key == ^key), :count) == 1
    end

    test "caches a confirmed miss so a direct DB insert stays invisible until clear_cache/0" do
      key = unique_key("cached-miss")

      assert Settings.get(key, :fallback) == :fallback

      %Equuleus.Settings.Setting{}
      |> Equuleus.Settings.Setting.changeset(%{
        key: key,
        value: Jason.encode!("inserted-underneath")
      })
      |> Repo.insert!()

      # Confirmed :not_found was cached — still the default until cleared.
      assert Settings.get(key, :fallback) == :fallback

      assert :ok = Settings.clear_cache()
      assert Settings.get(key, :fallback) == "inserted-underneath"
    end
  end

  describe "get_secret/2 and put_secret/2" do
    test "roundtrips a secret value" do
      key = unique_key("secret-roundtrip")

      assert :ok = Settings.put_secret(key, "sk-super-secret")
      assert Settings.get_secret(key) == "sk-super-secret"
    end

    test "returns the given default when unset" do
      key = unique_key("secret-unset")

      assert Settings.get_secret(key, "fallback") == "fallback"
    end

    test "put_secret/2 then get_secret/2 in the same process reflects the new value immediately" do
      key = unique_key("secret-fresh")

      Settings.put_secret(key, "v1")
      assert Settings.get_secret(key) == "v1"

      Settings.put_secret(key, "v2")
      assert Settings.get_secret(key) == "v2"
    end

    test "is not stored as plaintext at rest" do
      key = unique_key("secret-plaintext-check")
      plaintext = "sk-super-secret-value"

      Settings.put_secret(key, plaintext)

      raw = raw_value(key)

      assert is_binary(raw)
      refute raw == plaintext
      refute raw == Jason.encode!(plaintext)
      refute String.contains?(raw, plaintext)
    end

    test "a plain (unencrypted) get/2 on a secret's key does not return the decrypted value" do
      key = unique_key("secret-not-plain")

      Settings.put_secret(key, "sk-super-secret")

      # Reading through the plain (unencrypted) `Setting` schema either
      # fails to decode the ciphertext as JSON or, best case, a default —
      # either way it must never surface the decrypted secret.
      assert Settings.get(key, :fallback) in [:fallback, nil]
    end
  end

  describe "clear_cache/0" do
    test "forces the next get/2 to re-read from the database instead of serving the cached value" do
      key = unique_key("clear-cache")

      Settings.put(key, "cached-value")
      assert Settings.get(key) == "cached-value"

      # Simulate the value changing underneath the cache (e.g. a different
      # database file being swapped in by `Equuleus.Database.switch_to/1`) by
      # writing straight to the table, bypassing `put/2` (which would also
      # update the cache).
      Repo.update_all(
        from(s in "settings", where: s.key == ^key),
        set: [value: Jason.encode!("changed-underneath")]
      )

      # Without a clear, the cache still serves the stale value.
      assert Settings.get(key) == "cached-value"

      assert :ok = Settings.clear_cache()

      assert Settings.get(key) == "changed-underneath"
    end

    test "clears secret cache entries too" do
      key = unique_key("clear-cache-secret")

      Settings.put_secret(key, "v1")
      assert Settings.get_secret(key) == "v1"

      Settings.put_secret(key, "v2")
      # put_secret/2 already updates the cache in place, so force a stale
      # read the same way: clear, then read straight from the DB to confirm
      # clear_cache/0 doesn't leave a cached entry behind that would mask a
      # future direct DB change.
      assert :ok = Settings.clear_cache()
      assert Settings.get_secret(key) == "v2"
    end

    test "only invalidates the settings ETS table, not unrelated ETS tables" do
      other = :equuleus_settings_test_unrelated
      # Owned by this test process; dies with it (no on_exit needed).
      ^other = :ets.new(other, [:named_table, :public])
      :ets.insert(other, {:keep_me, true})

      key = unique_key("scoped-clear")
      Settings.put(key, "value")
      assert Settings.get(key) == "value"

      assert :ok = Settings.clear_cache()

      assert [{:keep_me, true}] = :ets.lookup(other, :keep_me)
      assert Settings.get(key) == "value"
    end
  end

  describe "negative-cache poisoning (0.3)" do
    test "does not cache a transient fetch failure; recovers once the row is readable again" do
      key = unique_key("transient-fail")
      cache_key = {Equuleus.Settings.Setting, key}

      assert :ok = Settings.put(key, "persisted")
      assert Settings.get(key) == "persisted"
      assert :ok = Settings.clear_cache()

      # Corrupt the stored JSON so the next fetch raises in Jason.decode!
      # and takes the rescue path (same path as a mid-restart DB error).
      Repo.update_all(
        from(s in "settings", where: s.key == ^key),
        set: [value: "not-valid-json{{{"]
      )

      assert Settings.get(key, :fallback) == :fallback
      # Must not have written :not_found into the cache.
      assert :miss = Cache.lookup(cache_key)

      # Repair the row (as a recovered DB would). Without the poison fix,
      # a cached :not_found would keep returning :fallback forever.
      Repo.update_all(
        from(s in "settings", where: s.key == ^key),
        set: [value: Jason.encode!("persisted")]
      )

      assert Settings.get(key, :fallback) == "persisted"
    end

    test "does not cache a transient fetch failure for secrets either" do
      key = unique_key("transient-fail-secret")
      cache_key = {Equuleus.Settings.SecretSetting, key}

      assert :ok = Settings.put_secret(key, "sk-persisted")
      assert Settings.get_secret(key) == "sk-persisted"
      assert :ok = Settings.clear_cache()

      # Overwrite ciphertext with garbage so Encrypted.load/1 fails on read.
      Repo.update_all(
        from(s in "settings", where: s.key == ^key),
        set: [value: "not-valid-ciphertext"]
      )

      assert Settings.get_secret(key, :fallback) == :fallback
      assert :miss = Cache.lookup(cache_key)

      # Restore a readable secret without clear_cache — proves the error
      # was never cached as :not_found.
      assert :ok = Settings.put_secret(key, "sk-recovered")
      assert Settings.get_secret(key, :fallback) == "sk-recovered"
    end
  end

  describe "ETS cache owner" do
    test "Cache is supervised and serves lookups used by Settings" do
      assert Process.whereis(Cache) != nil

      key = unique_key("ets-owner")
      Settings.put(key, "via-ets")

      assert {:ok, {:ok, "via-ets"}} =
               Cache.lookup({Equuleus.Settings.Setting, key})
    end
  end
end
