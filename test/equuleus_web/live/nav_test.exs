defmodule EquuleusWeb.NavTest do
  use EquuleusWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  test "chat page renders and highlights chat in the pages menu", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")

    assert has_element?(view, "#messages-empty")
    assert has_element?(view, "#main-content")
    assert has_element?(view, "#menu-chat.text-primary")
    refute has_element?(view, "#menu-companies.text-primary")
    assert has_element?(view, "#new-conversation")
    assert has_element?(view, "#conversation-search")
    assert has_element?(view, "#sidebar-settings")
    refute has_element?(view, "#nav-chat")
  end

  test "companies page highlights companies in the settings menu", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/companies")

    assert has_element?(view, "#add-company-button")
    assert has_element?(view, "#menu-companies.text-primary")
    refute has_element?(view, "#menu-chat.text-primary")
    assert has_element?(view, "#conversation-search")
    assert has_element?(view, "#conversations")
  end

  test "materials page highlights materials in the settings menu", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/materials")

    assert has_element?(view, "#add-material-button")
    assert has_element?(view, "#menu-materials.text-primary")
  end

  test "settings menu links navigate between pages", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")

    {:ok, view, _html} =
      view
      |> element("#menu-companies")
      |> render_click()
      |> follow_redirect(conn, ~p"/companies")

    assert has_element?(view, "#add-company-button")
    assert has_element?(view, "#menu-companies.text-primary")
  end
end
