defmodule Equuleus.ConfigTest do
  # Exercises the DB-backed `Equuleus.Settings` override, so this needs a
  # sandbox connection. Uses a fake, otherwise-unused module/key pair (not
  # a real config consumer like Equuleus.Edgar) so this can't collide with
  # Settings cache entries any other test in the suite touches.
  use Equuleus.DataCase, async: false

  alias Equuleus.Config
  alias Equuleus.Settings

  defmodule FakeModule do
  end

  defp unique_atom_key, do: :"opt_#{System.unique_integer([:positive, :monotonic])}"

  test "get/3 falls back to Application config when no Settings override exists" do
    key = unique_atom_key()
    Application.put_env(:equuleus, FakeModule, [{key, "from-app-env"}])
    on_exit(fn -> Application.delete_env(:equuleus, FakeModule) end)

    assert Config.get(FakeModule, key) == "from-app-env"
  end

  test "get/3 falls back to the given default when neither Settings nor Application config has it" do
    key = unique_atom_key()

    assert Config.get(FakeModule, key, "default-value") == "default-value"
  end

  test "get/3 prefers a Settings override ahead of Application config" do
    key = unique_atom_key()
    Application.put_env(:equuleus, FakeModule, [{key, "from-app-env"}])
    on_exit(fn -> Application.delete_env(:equuleus, FakeModule) end)

    Settings.put(Config.settings_key(FakeModule, key), "from-settings")

    assert Config.get(FakeModule, key) == "from-settings"
  end

  test "get/3 also sees an override written via Settings.put_secret/2 (e.g. a provider API key)" do
    key = unique_atom_key()

    Settings.put_secret(Config.settings_key(FakeModule, key), "from-secret-settings")

    assert Config.get(FakeModule, key) == "from-secret-settings"
  end

  describe "onboarding startup helpers" do
    setup do
      original_completed = Settings.get("onboarding_completed")
      original_show = Settings.get("show_welcome_on_startup")

      on_exit(fn ->
        Settings.put("onboarding_completed", original_completed)
        Settings.put("show_welcome_on_startup", original_show)
      end)

      :ok
    end

    test "welcome_path/0 is /welcome until onboarding is completed" do
      Settings.put("onboarding_completed", false)
      Settings.put("show_welcome_on_startup", false)

      refute Config.onboarding_completed?()
      assert Config.welcome_path() == "/welcome"
    end

    test "welcome_path/0 is / after onboarding unless show_welcome_on_startup is true" do
      Settings.put("onboarding_completed", true)
      Settings.put("show_welcome_on_startup", false)

      assert Config.onboarding_completed?()
      refute Config.show_welcome_on_startup?()
      assert Config.welcome_path() == "/"

      Settings.put("show_welcome_on_startup", true)
      assert Config.show_welcome_on_startup?()
      assert Config.welcome_path() == "/welcome"
    end
  end

  describe "keys a config_spec/0 declares as :secret" do
    defmodule SecretSpecModule do
      def config_spec do
        [
          %{key: :api_key, type: :secret, label: "API Key", required: true},
          %{key: :base_url, type: :string, label: "Base URL", required: false}
        ]
      end
    end

    test "get/3 serves a cached secret without re-querying it as an undecodable plain setting" do
      Settings.put_secret(Config.settings_key(SecretSpecModule, :api_key), "sk-secret")

      test_pid = self()
      handler_id = "config-test-#{System.unique_integer([:positive])}"

      :telemetry.attach(
        handler_id,
        [:equuleus, :repo, :query],
        fn _event, _measurements, metadata, _config ->
          if metadata.source == "settings", do: send(test_pid, :settings_query)
        end,
        nil
      )

      on_exit(fn -> :telemetry.detach(handler_id) end)

      assert Config.get(SecretSpecModule, :api_key) == "sk-secret"
      assert Config.get(SecretSpecModule, :api_key) == "sk-secret"
      refute_received :settings_query
    end

    test "get/3 still reads plain overrides for keys not declared as :secret" do
      Settings.put(Config.settings_key(SecretSpecModule, :base_url), "http://example.test")

      assert Config.get(SecretSpecModule, :base_url) == "http://example.test"
    end
  end
end
