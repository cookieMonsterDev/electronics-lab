defmodule EquuleusWeb.SettingsLiveTest do
  # `Equuleus.Settings`' `:persistent_term` cache is genuinely global to the
  # BEAM (see `Equuleus.Settings`'s moduledoc and `Equuleus.SettingsTest`) —
  # tests here that persist a real backend/module setting restore the
  # pre-test effective value via `on_exit` so they don't leak into other
  # test files. SQLite's Sandbox also doesn't isolate concurrent
  # transactions the way Postgres does, so this runs serialized like the
  # other ConnCase LiveView tests.
  use EquuleusWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Equuleus.Chat
  alias Equuleus.Config
  alias Equuleus.LLM
  alias Equuleus.Settings
  alias EquuleusWeb.SettingsLive

  defp restore_setting(module, key) do
    original = Config.get(module, key)
    on_exit(fn -> Settings.put(Config.settings_key(module, key), original) end)
  end

  defp restore_secret(module, key) do
    original = Config.get(module, key)
    on_exit(fn -> Settings.put_secret(Config.settings_key(module, key), original) end)
  end

  describe "AI Providers section" do
    test "renders a card per registered backend with its capabilities", %{conn: conn} do
      {:ok, view, html} = live(conn, ~p"/settings")

      for name <- LLM.backend_names() do
        assert has_element?(view, "#provider-card-#{name}")
      end

      assert html =~ "chat"
      assert html =~ "streaming"
      assert html =~ "embeddings"
    end

    test "the generic provider_card component renders differently for two different backends' specs" do
      ollama_html =
        render_component(&SettingsLive.provider_card/1, %{
          name: "ollama",
          module: Equuleus.LLM.Backend.Ollama,
          spec: Equuleus.LLM.Backend.Ollama.config_spec(),
          capabilities: Equuleus.LLM.Backend.Ollama.capabilities(),
          test_result: nil
        })

      anthropic_html =
        render_component(&SettingsLive.provider_card/1, %{
          name: "anthropic",
          module: Equuleus.LLM.Backend.Anthropic,
          spec: Equuleus.LLM.Backend.Anthropic.config_spec(),
          capabilities: Equuleus.LLM.Backend.Anthropic.capabilities(),
          test_result: nil
        })

      # Ollama's config_spec has no :secret fields (it's a local server) —
      # the generic renderer must not emit a password input for it.
      refute ollama_html =~ ~s(type="password")
      assert ollama_html =~ "Base URL"
      assert ollama_html =~ "Chat model"

      # Anthropic's config_spec has one :secret field (api_key) — the same
      # generic component must render a masked input for it, proving this
      # is genuinely driven by config_spec/0 rather than two hardcoded
      # per-backend templates.
      assert anthropic_html =~ ~s(type="password")
      assert anthropic_html =~ "API Key"

      assert ollama_html =~ "provider-form-ollama"
      assert anthropic_html =~ "provider-form-anthropic"
    end

    test "a configured secret never re-renders its stored value, only a presence placeholder" do
      restore_secret(Equuleus.LLM.Backend.Anthropic, :api_key)

      Settings.put_secret(
        Config.settings_key(Equuleus.LLM.Backend.Anthropic, :api_key),
        "sk-super-secret-value"
      )

      html =
        render_component(&SettingsLive.provider_card/1, %{
          name: "anthropic",
          module: Equuleus.LLM.Backend.Anthropic,
          spec: Equuleus.LLM.Backend.Anthropic.config_spec(),
          capabilities: Equuleus.LLM.Backend.Anthropic.capabilities(),
          test_result: nil
        })

      refute html =~ "sk-super-secret-value"
      assert html =~ "•••• (set)"
      assert html =~ ~s(value="")
    end

    test "an unset secret renders no presence placeholder" do
      # An atom that is neither a registered backend nor configured
      # anywhere — `Equuleus.Config.get/3` falls straight through to `nil`,
      # proving the placeholder is driven by actual presence, not always on.
      html =
        render_component(&SettingsLive.provider_card/1, %{
          name: "fake",
          module: EquuleusWeb.SettingsLiveTest.NeverConfiguredBackend,
          spec: [%{key: :api_key, type: :secret, label: "API Key", required: true}],
          capabilities: [:chat],
          test_result: nil
        })

      refute html =~ "•••• (set)"
    end

    test "saving a provider's :string field persists through Equuleus.Settings and Equuleus.Config",
         %{
           conn: conn
         } do
      restore_setting(Equuleus.LLM.Backend.Ollama, :base_url)

      {:ok, view, _html} = live(conn, ~p"/settings")

      view
      |> form("#provider-form-ollama", %{
        "backend" => "ollama",
        "field" => %{
          "base_url" => "http://custom-ollama:9999",
          "chat_model" => "qwen3",
          "embed_model" => "nomic-embed-text"
        }
      })
      |> render_submit()

      assert Config.get(Equuleus.LLM.Backend.Ollama, :base_url) == "http://custom-ollama:9999"
    end

    test "saving a provider's :secret field persists via Settings.put_secret/2, not Settings.put/2",
         %{
           conn: conn
         } do
      restore_secret(Equuleus.LLM.Backend.Anthropic, :api_key)

      {:ok, view, _html} = live(conn, ~p"/settings")

      view
      |> form("#provider-form-anthropic", %{
        "backend" => "anthropic",
        "field" => %{
          "api_key" => "sk-new-test-key",
          "base_url" => "https://api.anthropic.com",
          "default_model" => "claude-opus-4-8",
          "max_tokens" => "16000"
        }
      })
      |> render_submit()

      assert Config.get(Equuleus.LLM.Backend.Anthropic, :api_key) == "sk-new-test-key"
    end

    test "leaving a secret field blank on save doesn't clear the stored value", %{conn: conn} do
      restore_secret(Equuleus.LLM.Backend.Anthropic, :api_key)

      Settings.put_secret(
        Config.settings_key(Equuleus.LLM.Backend.Anthropic, :api_key),
        "sk-keep-me"
      )

      {:ok, view, _html} = live(conn, ~p"/settings")

      view
      |> form("#provider-form-anthropic", %{
        "backend" => "anthropic",
        "field" => %{
          "api_key" => "",
          "base_url" => "https://api.anthropic.com",
          "default_model" => "claude-opus-4-8",
          "max_tokens" => "16000"
        }
      })
      |> render_submit()

      assert Config.get(Equuleus.LLM.Backend.Anthropic, :api_key) == "sk-keep-me"
    end

    test "test connection shows a success badge", %{conn: conn} do
      Req.Test.stub(Equuleus.LLM.Backend.Anthropic, fn conn ->
        Req.Test.json(conn, %{
          "content" => [%{"type" => "text", "text" => "pong"}],
          "stop_reason" => "end_turn",
          "usage" => %{"input_tokens" => 1, "output_tokens" => 1}
        })
      end)

      {:ok, view, _html} = live(conn, ~p"/settings")

      html =
        view
        |> element("#test-connection-anthropic")
        |> render_click()

      assert html =~ "Connected"
      assert has_element?(view, "#test-result-anthropic[data-result='ok']")
    end

    test "test connection shows an error badge", %{conn: conn} do
      Req.Test.stub(Equuleus.LLM.Backend.Anthropic, fn conn ->
        conn |> Plug.Conn.put_status(500) |> Req.Test.json(%{"error" => "boom"})
      end)

      {:ok, view, _html} = live(conn, ~p"/settings")

      html =
        view
        |> element("#test-connection-anthropic")
        |> render_click()

      assert has_element?(view, "#test-result-anthropic[data-result='error']")
      assert html =~ "http_error"
    end

    test "picking the active chat backend persists and is reflected in Equuleus.LLM.default_backend/0",
         %{conn: conn} do
      original = LLM.default_backend()
      on_exit(fn -> Settings.put(Config.settings_key(LLM, :default_backend), original) end)

      {:ok, view, _html} = live(conn, ~p"/settings")

      view
      |> element("#active-chat-backend-form")
      |> render_change(%{"backend" => "ollama"})

      assert LLM.default_backend() == "ollama"
      assert has_element?(view, "#active-chat-backend-ollama[checked]")
    end

    test "picking the active embedding backend persists and is reflected in Equuleus.LLM.embed_backend_name/0",
         %{conn: conn} do
      original = LLM.embed_backend_name()
      on_exit(fn -> Settings.put(Config.settings_key(LLM, :embed_backend), original) end)

      {:ok, view, _html} = live(conn, ~p"/settings")

      view
      |> element("#embed-backend-form")
      |> render_change(%{"backend" => "openai"})

      assert LLM.embed_backend_name() == "openai"
    end

    test "the embedding backend picker only offers backends with the :embeddings capability", %{
      conn: conn
    } do
      {:ok, view, _html} = live(conn, ~p"/settings")

      # Anthropic has no embeddings endpoint (see Equuleus.LLM.Backend.Anthropic).
      refute has_element?(view, "#embed-backend-picker option[value='anthropic']")
      assert has_element?(view, "#embed-backend-picker option[value='ollama']")
      assert has_element?(view, "#embed-backend-picker option[value='openai']")
      assert has_element?(view, "#embed-backend-picker option[value='gemini']")
    end
  end

  describe "SEC EDGAR section" do
    test "renders the current EDGAR/scraper user agents and explains why they're needed", %{
      conn: conn
    } do
      {:ok, _view, html} = live(conn, ~p"/settings")

      assert html =~ "fair-access"
      assert html =~ "Equuleus/test (test@example.com)"
    end

    test "saving EDGAR settings persists through Equuleus.Settings", %{conn: conn} do
      restore_setting(Equuleus.Edgar, :user_agent)
      restore_setting(Equuleus.Scraper, :user_agent)

      {:ok, view, _html} = live(conn, ~p"/settings")

      view
      |> form("#edgar-settings-form", %{
        "edgar_user_agent" => "MyApp/1.0 (me@example.com)",
        "scraper_user_agent" => "MyApp-Scraper/1.0 (me@example.com)"
      })
      |> render_submit()

      assert Config.get(Equuleus.Edgar, :user_agent) == "MyApp/1.0 (me@example.com)"
      assert Config.get(Equuleus.Scraper, :user_agent) == "MyApp-Scraper/1.0 (me@example.com)"
    end
  end

  describe "Prompts section" do
    test "lists existing prompt presets, marking the default", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/settings")

      assert html =~ "Financial research"
      assert html =~ "default"
    end

    test "creating a prompt preset via the modal form", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/settings")

      view |> element("#add-preset-button") |> render_click()
      assert has_element?(view, "#preset-modal[open]")

      view
      |> form("#preset-form", %{
        "name" => "Quick summary",
        "description" => "Short, to-the-point answers",
        "content" => "Answer concisely."
      })
      |> render_submit()

      assert Enum.any?(Chat.list_prompt_presets(), &(&1.name == "Quick summary"))
    end

    test "editing a prompt preset via the modal form", %{conn: conn} do
      {:ok, preset} = Chat.create_prompt_preset(%{name: "Draft", content: "Draft content"})

      {:ok, view, _html} = live(conn, ~p"/settings")

      view
      |> element("#prompt-preset-#{preset.id} button", "Edit")
      |> render_click()

      assert has_element?(view, "#preset-name[value='Draft']")

      view
      |> form("#preset-form", %{
        "preset_id" => to_string(preset.id),
        "name" => "Draft (renamed)",
        "content" => "Updated content"
      })
      |> render_submit()

      updated = Chat.get_prompt_preset!(preset.id)
      assert updated.name == "Draft (renamed)"
      assert updated.content == "Updated content"
    end

    test "setting a preset as default", %{conn: conn} do
      {:ok, preset} = Chat.create_prompt_preset(%{name: "Alt scenario", content: "Alt content"})

      {:ok, view, _html} = live(conn, ~p"/settings")

      view
      |> element("#prompt-preset-#{preset.id} button", "Set default")
      |> render_click()

      assert Chat.default_prompt_preset().id == preset.id
    end

    test "deleting a prompt preset", %{conn: conn} do
      {:ok, preset} =
        Chat.create_prompt_preset(%{name: "Disposable", content: "Disposable content"})

      {:ok, view, _html} = live(conn, ~p"/settings")
      assert has_element?(view, "#prompt-preset-#{preset.id}")

      view
      |> element("#prompt-preset-#{preset.id} button", "Delete")
      |> render_click()

      refute has_element?(view, "#prompt-preset-#{preset.id}")
      assert_raise Ecto.NoResultsError, fn -> Chat.get_prompt_preset!(preset.id) end
    end
  end

  describe "nav" do
    test "the primary nav links to /settings", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/")
      assert html =~ ~s(href="/settings")
    end
  end
end
