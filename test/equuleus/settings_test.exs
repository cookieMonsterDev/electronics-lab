defmodule Equuleus.SettingsTest do
  # `:persistent_term` caching is genuinely global to the BEAM (not
  # transactional like the DB writes DataCase rolls back), so every test
  # here uses its own unique key to avoid cross-test cache pollution within
  # the same suite run.
  use Equuleus.DataCase, async: false

  alias Equuleus.Settings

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
end
