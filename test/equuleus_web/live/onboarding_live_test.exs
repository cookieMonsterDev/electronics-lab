defmodule EquuleusWeb.OnboardingLiveTest do
  use EquuleusWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Equuleus.Config
  alias Equuleus.Materials
  alias Equuleus.Settings

  defp restore_onboarding_flags do
    original_completed = Settings.get("onboarding_completed")
    original_show = Settings.get("show_welcome_on_startup")
    original_edgar = Config.get(Equuleus.Edgar, :user_agent)
    original_scraper = Config.get(Equuleus.Scraper, :user_agent)
    original_chat = Config.get(Equuleus.LLM, :default_backend)
    original_embed = Config.get(Equuleus.LLM, :embed_backend)
    original_materials = Config.get(Equuleus.Materials, :materials_dir)

    on_exit(fn ->
      Settings.put("onboarding_completed", original_completed)
      Settings.put("show_welcome_on_startup", original_show)
      Settings.put(Config.settings_key(Equuleus.Edgar, :user_agent), original_edgar)
      Settings.put(Config.settings_key(Equuleus.Scraper, :user_agent), original_scraper)
      Settings.put(Config.settings_key(Equuleus.LLM, :default_backend), original_chat)
      Settings.put(Config.settings_key(Equuleus.LLM, :embed_backend), original_embed)
      Settings.put(Config.settings_key(Equuleus.Materials, :materials_dir), original_materials)
    end)
  end

  setup do
    restore_onboarding_flags()
    Settings.put("onboarding_completed", false)

    # `Ollama.available?/0` runs after connect via `:run_health_checks`;
    # test config routes that through `Req.Test`, so every onboarding mount
    # needs a stub or the async check raises.
    Req.Test.stub(Equuleus.LLM.Backend.Ollama, fn conn ->
      Req.Test.json(conn, %{"models" => [%{"name" => "nomic-embed-text"}]})
    end)

    :ok
  end

  test "renders the welcome step and advances with Next", %{conn: conn} do
    {:ok, view, html} = live(conn, ~p"/welcome")

    assert html =~ "Welcome to Equuleus"
    assert has_element?(view, "#onboarding-step-welcome")

    view |> element("#onboarding-next") |> render_click()
    assert has_element?(view, "#onboarding-step-data")
  end

  test "Skip advances past the current step", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/welcome")

    view |> element("#onboarding-next") |> render_click()
    assert has_element?(view, "#onboarding-step-data")

    view |> element("#onboarding-skip") |> render_click()
    assert has_element?(view, "#onboarding-step-edgar")
  end

  test "Finish commits drafts, marks onboarding complete, and redirects home", %{conn: conn} do
    materials_dir =
      Path.join(System.tmp_dir!(), "equuleus-onboard-#{System.unique_integer([:positive])}")

    File.mkdir_p!(materials_dir)
    on_exit(fn -> File.rm_rf(materials_dir) end)

    {:ok, view, _html} = live(conn, ~p"/welcome")

    # Walk to data → set materials via PathPicker → edgar → finish.
    view |> element("#onboarding-next") |> render_click()

    view
    |> form("#materials-dir-picker-form", %{"path" => materials_dir})
    |> render_submit()

    assert has_element?(view, "#onboarding-materials-dir", materials_dir)

    view |> element("#onboarding-next") |> render_click()

    view
    |> form("#edgar-draft-form", %{"edgar_email" => "researcher@example.com"})
    |> render_change()

    assert has_element?(view, "#edgar-ua-preview", "Equuleus (researcher@example.com)")

    view |> element("#onboarding-next") |> render_click()
    assert has_element?(view, "#onboarding-step-ai")

    view |> element("#onboarding-next") |> render_click()
    assert has_element?(view, "#onboarding-step-finish")

    {:ok, _view, _html} =
      view
      |> element("#onboarding-finish")
      |> render_click()
      |> follow_redirect(conn, ~p"/")

    assert Settings.get("onboarding_completed") == true
    assert Config.get(Equuleus.Edgar, :user_agent) == "Equuleus (researcher@example.com)"
    assert Materials.materials_dir() == Path.expand(materials_dir)
  end

  test "data step exposes PathPicker controls for create/open in web mode", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/welcome")
    view |> element("#onboarding-next") |> render_click()

    assert has_element?(view, "#create-database-picker")
    assert has_element?(view, "#open-database-picker")
    assert has_element?(view, "#materials-dir-picker")

    bad = Path.join(System.tmp_dir!(), "not-a-db-#{System.unique_integer([:positive])}.txt")
    File.write!(bad, "hello")
    on_exit(fn -> File.rm(bad) end)

    view
    |> form("#open-database-picker-form", %{"path" => bad})
    |> render_submit()

    assert render(view) =~ "isn&#39;t a SQLite database file"
  end

  test "AI step resolves async health checks after connect", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/welcome")

    view |> element("#onboarding-next") |> render_click()
    view |> element("#onboarding-next") |> render_click()
    view |> element("#onboarding-next") |> render_click()

    assert has_element?(view, "#onboarding-step-ai")
    html = render(view)
    refute html =~ "checking…"
    assert has_element?(view, "#ollama-status")
    assert has_element?(view, "#pdftotext-status")
  end

  test "Settings General section can re-open the setup guide", %{conn: conn} do
    Settings.put("onboarding_completed", true)

    {:ok, view, _html} = live(conn, ~p"/settings")
    assert has_element?(view, "#rerun-setup-guide")

    {:ok, welcome, _html} =
      view
      |> element("#rerun-setup-guide")
      |> render_click()
      |> follow_redirect(conn, ~p"/welcome")

    assert has_element?(welcome, "#onboarding-wizard")
  end
end
