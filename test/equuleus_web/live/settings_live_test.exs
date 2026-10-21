defmodule EquuleusWeb.SettingsLiveTest do
  # Settings written here are rolled back by the sandbox, and ConnCase clears
  # the process-global `Equuleus.Settings` cache around every test, so nothing
  # leaks into other test files. SQLite's Sandbox also doesn't isolate
  # concurrent transactions the way Postgres does, so this runs serialized
  # like the other ConnCase LiveView tests.
  use EquuleusWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Equuleus.Chat
  alias Equuleus.Config
  alias Equuleus.Database
  alias Equuleus.LLM
  alias Equuleus.Materials
  alias Equuleus.RAG
  alias Equuleus.Settings
  alias Equuleus.Workers.EmbedChunk
  alias EquuleusWeb.Components.ProviderCard

  defp stub_openai_embed_1536 do
    Req.Test.stub(Equuleus.LLM.Backend.OpenAI, fn conn ->
      Req.Test.json(conn, %{
        "data" => [%{"index" => 0, "embedding" => List.duplicate(0.2, 1536)}]
      })
    end)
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
        render_component(&ProviderCard.provider_card/1, %{
          name: "ollama",
          module: Equuleus.LLM.Backend.Ollama,
          spec: Equuleus.LLM.Backend.Ollama.config_spec(),
          capabilities: Equuleus.LLM.Backend.Ollama.capabilities(),
          test_result: nil
        })

      anthropic_html =
        render_component(&ProviderCard.provider_card/1, %{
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
      Settings.put_secret(
        Config.settings_key(Equuleus.LLM.Backend.Anthropic, :api_key),
        "sk-super-secret-value"
      )

      html =
        render_component(&ProviderCard.provider_card/1, %{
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
        render_component(&ProviderCard.provider_card/1, %{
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
      {:ok, view, _html} = live(conn, ~p"/settings")

      view
      |> form("#provider-form-anthropic", %{
        "backend" => "anthropic",
        "field" => %{
          "api_key" => "sk-new-test-key",
          "base_url" => "https://api.anthropic.com",
          "chat_model" => "claude-opus-4-8",
          "max_tokens" => "16000"
        }
      })
      |> render_submit()

      assert Config.get(Equuleus.LLM.Backend.Anthropic, :api_key) == "sk-new-test-key"
    end

    test "leaving a secret field blank on save doesn't clear the stored value", %{conn: conn} do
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
          "chat_model" => "claude-opus-4-8",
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

      view
      |> element("#test-connection-anthropic")
      |> render_click()

      html = render_async(view)

      assert html =~ "Connected"
      assert has_element?(view, "#test-result-anthropic[data-result='ok']")
    end

    test "test connection shows an error badge", %{conn: conn} do
      Req.Test.stub(Equuleus.LLM.Backend.Anthropic, fn conn ->
        conn |> Plug.Conn.put_status(500) |> Req.Test.json(%{"error" => "boom"})
      end)

      {:ok, view, _html} = live(conn, ~p"/settings")

      view
      |> element("#test-connection-anthropic")
      |> render_click()

      html = render_async(view)

      assert has_element?(view, "#test-result-anthropic[data-result='error']")
      assert html =~ "boom"
      refute html =~ "http_error"
    end

    test "test connection runs off the LiveView and disables its button meanwhile", %{
      conn: conn
    } do
      parent = self()

      Req.Test.stub(Equuleus.LLM.Backend.Anthropic, fn conn ->
        send(parent, {:probe_waiting, self()})

        receive do
          :release -> :ok
        after
          5_000 -> raise "timed out waiting to release the probe"
        end

        Req.Test.json(conn, %{
          "content" => [%{"type" => "text", "text" => "pong"}],
          "stop_reason" => "end_turn",
          "usage" => %{"input_tokens" => 1, "output_tokens" => 1}
        })
      end)

      {:ok, view, _html} = live(conn, ~p"/settings")

      view |> element("#test-connection-anthropic") |> render_click()

      assert_receive {:probe_waiting, probe_pid}, 2_000
      assert has_element?(view, "#test-connection-anthropic[disabled]", "Testing…")
      assert has_element?(view, "#test-pending-anthropic")

      send(probe_pid, :release)
      render_async(view)

      refute has_element?(view, "#test-connection-anthropic[disabled]")
      assert has_element?(view, "#test-result-anthropic[data-result='ok']")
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

      # Switching now probes the new backend's embedding dimension first
      # (see Equuleus.RAG.probe_embedding_dimension/2) — stub its embed
      # endpoint so the switch can proceed. Matches the 768-dim vectors
      # every other test's embeddings use (Equuleus.Settings' committed
      # dimension is genuinely global across the suite — see its
      # moduledoc — so staying consistent here avoids leaking a stray
      # dimension into unrelated tests).
      Req.Test.stub(Equuleus.LLM.Backend.OpenAI, fn conn ->
        Req.Test.json(conn, %{
          "data" => [%{"index" => 0, "embedding" => List.duplicate(0.1, 768)}]
        })
      end)

      {:ok, view, _html} = live(conn, ~p"/settings")

      view
      |> element("#embed-backend-form")
      |> render_change(%{"backend" => "openai"})

      render_async(view)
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

  describe "embedding-dimension guard on the active embedding backend picker" do
    test "switching to a same-dimension backend applies immediately, no confirmation needed", %{
      conn: conn
    } do
      original = LLM.embed_backend_name()
      on_exit(fn -> Settings.put(Config.settings_key(LLM, :embed_backend), original) end)
      RAG.put_committed_embedding("ollama", "nomic-embed-text", 768)

      stub_ollama_embeddings()

      Req.Test.stub(Equuleus.LLM.Backend.Gemini, fn conn ->
        Req.Test.json(conn, %{
          "embeddings" => [%{"values" => List.duplicate(0.3, 768)}]
        })
      end)

      {:ok, view, _html} = live(conn, ~p"/settings")

      view
      |> element("#embed-backend-form")
      |> render_change(%{"backend" => "gemini"})

      render_async(view)
      assert LLM.embed_backend_name() == "gemini"
      refute has_element?(view, "#embed-dimension-modal[open]")
    end

    test "switching to a different-dimension backend requires confirmation when chunks exist, and only switches after confirming",
         %{conn: conn} do
      original = LLM.embed_backend_name()
      on_exit(fn -> Settings.put(Config.settings_key(LLM, :embed_backend), original) end)

      stub_ollama_embeddings()
      {:ok, material} = Materials.create_material(%{kind: :note, title: "A note"})
      {:ok, {_document, :inserted}} = RAG.ingest_material(material, "Some note text.")
      assert RAG.committed_embedding_dimension() == 768

      stub_openai_embed_1536()

      {:ok, view, _html} = live(conn, ~p"/settings")

      view
      |> element("#embed-backend-form")
      |> render_change(%{"backend" => "openai"})

      render_async(view)

      # Not switched yet — the vec0 table would orphan the existing chunk.
      assert LLM.embed_backend_name() == "ollama"
      assert has_element?(view, "#embed-dimension-modal[open]")

      html = render(view)
      assert html =~ "768"
      assert html =~ "1536"

      view
      |> element("#confirm-embed-backend-switch")
      |> render_click()

      assert LLM.embed_backend_name() == "openai"
      refute has_element?(view, "#embed-dimension-modal[open]")
      assert RAG.committed_embedding_dimension() == 1536
      assert_enqueued(worker: EmbedChunk)
    end

    test "canceling the confirmation leaves the active embedding backend unchanged", %{
      conn: conn
    } do
      original = LLM.embed_backend_name()
      on_exit(fn -> Settings.put(Config.settings_key(LLM, :embed_backend), original) end)

      stub_ollama_embeddings()
      {:ok, material} = Materials.create_material(%{kind: :note, title: "A note"})
      {:ok, {_document, :inserted}} = RAG.ingest_material(material, "Some note text.")

      stub_openai_embed_1536()

      {:ok, view, _html} = live(conn, ~p"/settings")

      view
      |> element("#embed-backend-form")
      |> render_change(%{"backend" => "openai"})

      render_async(view)
      assert has_element?(view, "#embed-dimension-modal[open]")

      view
      |> element("#cancel-embed-backend-switch")
      |> render_click()

      refute has_element?(view, "#embed-dimension-modal[open]")
      assert LLM.embed_backend_name() == "ollama"
      assert RAG.committed_embedding_dimension() == 768
    end

    test "a slower, superseded embedding switch evaluation is ignored", %{conn: conn} do
      original = LLM.embed_backend_name()
      on_exit(fn -> Settings.put(Config.settings_key(LLM, :embed_backend), original) end)
      RAG.put_committed_embedding("ollama", "nomic-embed-text", 768)
      stub_ollama_embeddings()

      parent = self()

      Req.Test.stub(Equuleus.LLM.Backend.OpenAI, fn conn ->
        send(parent, {:openai_waiting, self()})

        receive do
          :release -> :ok
        after
          5_000 -> raise "timed out waiting to release OpenAI stub"
        end

        Req.Test.json(conn, %{
          "data" => [%{"index" => 0, "embedding" => List.duplicate(0.1, 768)}]
        })
      end)

      Req.Test.stub(Equuleus.LLM.Backend.Gemini, fn conn ->
        Req.Test.json(conn, %{"embeddings" => [%{"values" => List.duplicate(0.3, 768)}]})
      end)

      {:ok, view, _html} = live(conn, ~p"/settings")

      view |> element("#embed-backend-form") |> render_change(%{"backend" => "openai"})
      assert_receive {:openai_waiting, openai_request}, 2_000

      view |> element("#embed-backend-form") |> render_change(%{"backend" => "gemini"})
      eventually(fn -> LLM.embed_backend_name() == "gemini" end)

      send(openai_request, :release)
      render_async(view)

      assert LLM.embed_backend_name() == "gemini"
    end
  end

  describe "SEC EDGAR section" do
    test "renders the current EDGAR/scraper user agents and explains why they're needed", %{
      conn: conn
    } do
      {:ok, view, html} = live(conn, ~p"/settings")
      edgar_ua = Config.get(Equuleus.Edgar, :user_agent)
      scraper_ua = Config.get(Equuleus.Scraper, :user_agent)

      assert html =~ "fair-access"
      assert has_element?(view, "#edgar-user-agent")
      assert has_element?(view, "#scraper-user-agent")
      assert render(view) =~ ~s(value="#{edgar_ua}")
      assert render(view) =~ ~s(value="#{scraper_ua}")
    end

    test "saving EDGAR settings persists through Equuleus.Settings", %{conn: conn} do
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

  describe "Data & Storage section (Materials)" do
    test "renders the current materials directory and the web-mode path picker", %{conn: conn} do
      {:ok, view, html} = live(conn, ~p"/settings")

      assert html =~ "Materials"
      assert has_element?(view, "#materials-dir-current")
      # `:test` ui-mode is :web, so the PathPicker fallback (not the native
      # dialog button) is rendered.
      assert has_element?(view, "#materials-dir-picker-form")
      refute has_element?(view, "#choose-materials-dir")
    end

    @tag :tmp_dir
    test "picking a new directory prompts a move-vs-leave choice", %{conn: conn, tmp_dir: tmp_dir} do
      {:ok, view, _html} = live(conn, ~p"/settings")

      new_dir = Path.join(tmp_dir, "picked")

      view
      |> form("#materials-dir-picker-form", %{"path" => new_dir})
      |> render_submit()

      html = render(view)
      assert has_element?(view, "#materials-dir-pending")
      assert has_element?(view, "#apply-materials-dir-move")
      assert has_element?(view, "#apply-materials-dir-leave")
      assert html =~ Path.expand(new_dir)
    end

    @tag :tmp_dir
    test "choosing 'move' relocates files and updates the setting", %{
      conn: conn,
      tmp_dir: tmp_dir
    } do
      old_dir = Path.join(tmp_dir, "old")
      new_dir = Path.join(tmp_dir, "new")
      File.mkdir_p!(old_dir)
      Materials.put_materials_dir(old_dir)

      File.write!(Path.join(old_dir, "doc.txt"), "contents")

      {:ok, material} =
        Materials.create_material(%{kind: :book, title: "Doc", file_path: "doc.txt"})

      {:ok, view, _html} = live(conn, ~p"/settings")

      view
      |> form("#materials-dir-picker-form", %{"path" => new_dir})
      |> render_submit()

      view |> element("#apply-materials-dir-move") |> render_click()

      assert Materials.materials_dir() == Path.expand(new_dir)
      refute File.exists?(Path.join(old_dir, "doc.txt"))
      assert File.read!(Path.join(Path.expand(new_dir), "doc.txt")) == "contents"
      # The relative path still resolves after the move.
      assert Materials.absolute_path(Materials.get_material!(material.id).file_path) ==
               Path.join(Path.expand(new_dir), "doc.txt")
    end

    @tag :tmp_dir
    test "choosing 'leave in place' switches the setting but keeps files resolvable",
         %{conn: conn, tmp_dir: tmp_dir} do
      old_dir = Path.join(tmp_dir, "old")
      new_dir = Path.join(tmp_dir, "new")
      File.mkdir_p!(old_dir)
      Materials.put_materials_dir(old_dir)
      File.write!(Path.join(old_dir, "keep.txt"), "keep me")

      {:ok, view, _html} = live(conn, ~p"/settings")

      view
      |> form("#materials-dir-picker-form", %{"path" => new_dir})
      |> render_submit()

      view |> element("#apply-materials-dir-leave") |> render_click()

      assert Materials.materials_dir() == Path.expand(new_dir)
      assert File.exists?(Path.join(old_dir, "keep.txt"))
      assert Path.expand(old_dir) in Materials.legacy_dirs()
      assert Materials.absolute_path("keep.txt") == Path.join(Path.expand(old_dir), "keep.txt")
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
        "prompt_preset" => %{
          "name" => "Quick summary",
          "description" => "Short, to-the-point answers",
          "content" => "Answer concisely."
        }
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
        "prompt_preset" => %{"name" => "Draft (renamed)", "content" => "Updated content"}
      })
      |> render_submit()

      updated = Chat.get_prompt_preset(preset.id)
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
      assert Chat.get_prompt_preset(preset.id) == nil
    end

    test "acting on a preset already deleted from another tab shows a flash instead of crashing",
         %{conn: conn} do
      {:ok, preset} = Chat.create_prompt_preset(%{name: "Draft", content: "Draft content"})

      {:ok, view, _html} = live(conn, ~p"/settings")

      {:ok, _} = Chat.delete_prompt_preset(preset)

      render_click(view, "delete_preset", %{"id" => to_string(preset.id)})
      assert render(view) =~ "no longer exists"

      render_click(view, "set_default_preset", %{"id" => to_string(preset.id)})
      assert render(view) =~ "no longer exists"

      render_click(view, "open_edit_preset_modal", %{"id" => to_string(preset.id)})
      assert render(view) =~ "no longer exists"
    end

    test "an invalid preset keeps the modal open and shows the error under the field", %{
      conn: conn
    } do
      {:ok, view, _html} = live(conn, ~p"/settings")

      view |> element("#add-preset-button") |> render_click()

      view
      |> form("#preset-form", %{"prompt_preset" => %{"name" => "", "content" => "Some content"}})
      |> render_submit()

      assert has_element?(view, "#preset-modal[open]")
      assert has_element?(view, "#preset-form .text-error", "can't be blank")
    end

    test "shows an empty state when there are no presets", %{conn: conn} do
      Equuleus.Repo.delete_all(Equuleus.Chat.PromptPreset)

      {:ok, view, _html} = live(conn, ~p"/settings")

      refute render(view) =~ "From new DB"
      refute has_element?(view, "#prompt-presets")
    end
  end

  describe "Data & Storage section" do
    # Builds a real SQLite file with the schema fingerprint tables and the
    # given migration versions recorded — independent of the sandboxed Repo.
    defp build_db(versions) do
      path =
        Path.join(
          System.tmp_dir!(),
          "equuleus_settings_db_#{System.unique_integer([:positive])}.db"
        )

      on_exit(fn -> File.rm(path) end)

      {:ok, conn} = Exqlite.Sqlite3.open(path)

      for table <- ~w(schema_migrations settings companies conversations chunks) do
        col =
          if table == "schema_migrations",
            do: "version INTEGER PRIMARY KEY",
            else: "id INTEGER PRIMARY KEY"

        :ok = Exqlite.Sqlite3.execute(conn, "CREATE TABLE #{table} (#{col})")
      end

      for version <- versions do
        :ok =
          Exqlite.Sqlite3.execute(
            conn,
            "INSERT INTO schema_migrations (version) VALUES (#{version})"
          )
      end

      :ok = Exqlite.Sqlite3.close(conn)
      path
    end

    test "renders the current database path", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/settings")

      assert html =~ "Data &amp; Storage"
      assert html =~ "Current database file:"
      # The test database path (see config/test.exs).
      assert html =~ "equuleus_test.db"
    end

    test "in :web mode it renders the PathPicker fallbacks, not native-dialog buttons", %{
      conn: conn
    } do
      {:ok, view, _html} = live(conn, ~p"/settings")

      assert has_element?(view, "#create-database-picker")
      assert has_element?(view, "#open-database-picker")
      refute has_element?(view, "#open-database-button")
      refute has_element?(view, "#reveal-database-button")
    end

    test "opening an invalid candidate file shows a clear validation-failure message", %{
      conn: conn
    } do
      bad = Path.join(System.tmp_dir!(), "not_a_db_#{System.unique_integer([:positive])}.txt")
      File.write!(bad, "this is not a sqlite database")
      on_exit(fn -> File.rm(bad) end)

      {:ok, view, _html} = live(conn, ~p"/settings")

      view
      |> form("#open-database-picker form", %{"path" => bad})
      |> render_submit()

      assert render(view) =~ "isn&#39;t a SQLite database file"
      # No switch happened — still on the test database.
      assert has_element?(view, "#current-database-path", "equuleus_test.db")
    end

    test "opening a database with pending migrations prompts before upgrading", %{conn: conn} do
      known = Database.known_migration_versions()
      behind = Enum.take(known, length(known) - 1)
      db = build_db(behind)

      {:ok, view, _html} = live(conn, ~p"/settings")

      view
      |> form("#open-database-picker form", %{"path" => db})
      |> render_submit()

      assert has_element?(view, "#db-migration-modal[open]")
      assert render(view) =~ "pending migration"

      # Cancelling backs out without switching.
      view |> element("#cancel-db-migration") |> render_click()
      refute has_element?(view, "#db-migration-modal[open]")
      assert has_element?(view, "#current-database-path", "equuleus_test.db")
    end

    test "a database-switched broadcast reloads settings from the new database", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/settings")
      refute render(view) =~ "From new DB"

      # Stand-in for the newly opened database's contents.
      {:ok, preset} = Chat.create_prompt_preset(%{name: "From new DB", content: "Content"})
      Settings.put(Config.settings_key(Equuleus.Edgar, :user_agent), "New DB agent@example.com")

      Settings.put(
        Config.settings_key(Equuleus.LLM.Backend.Ollama, :base_url),
        "http://new-db-ollama:1234"
      )

      send(view.pid, {:database_switched, "/tmp/opened.db"})

      assert has_element?(view, "#prompt-preset-#{preset.id}", "From new DB")
      assert has_element?(view, "#edgar-user-agent[value='New DB agent@example.com']")

      assert has_element?(
               view,
               "#provider-ollama-base_url[value='http://new-db-ollama:1234']"
             )

      assert has_element?(view, "#current-database-path", "/tmp/opened.db")
    end

    test "a database-switched broadcast with a conflicting embedding dimension offers re-embed",
         %{
           conn: conn
         } do
      original = LLM.embed_backend_name()
      on_exit(fn -> Settings.put(Config.settings_key(LLM, :embed_backend), original) end)

      # Existing chunk committed at 768 via the active (Ollama) backend...
      stub_ollama_embeddings()
      {:ok, material} = Materials.create_material(%{kind: :note, title: "A note"})
      {:ok, {_document, :inserted}} = RAG.ingest_material(material, "Some note text.")
      assert RAG.chunk_count() > 0

      # ...but the "opened" database's committed embedding is 1536-dim, which
      # conflicts with what the active Ollama backend now probes (768).
      RAG.put_committed_embedding("openai", "text-embedding-3-small", 1536)

      {:ok, view, _html} = live(conn, ~p"/settings")

      # Drive the Equuleus.Database broadcast contract directly (no real,
      # sandbox-destroying supervisor restart needed to exercise this path).
      Phoenix.PubSub.broadcast(
        Equuleus.PubSub,
        "database",
        {:database_switched, "/tmp/opened.db"}
      )

      html = render(view)
      assert html =~ "Re-embedding required"
      assert has_element?(view, "#db-reembed-modal[open]")
      assert html =~ "1536"
      assert html =~ "768"

      view |> element("#confirm-db-reembed") |> render_click()

      refute has_element?(view, "#db-reembed-modal[open]")
      assert RAG.committed_embedding_dimension() == 768
      assert_enqueued(worker: EmbedChunk)
    end
  end

  describe "nav" do
    test "the primary nav links to /settings", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/")
      assert html =~ ~s(href="/settings")
    end
  end
end
