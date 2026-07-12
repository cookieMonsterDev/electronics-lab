defmodule EquuleusWeb.NavTest do
  use EquuleusWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  test "chat page renders and highlights the chat nav link", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")

    assert has_element?(view, "#chat-placeholder")
    assert has_element?(view, "#nav-chat.btn-active")
    refute has_element?(view, "#nav-companies.btn-active")
  end

  test "companies page renders and highlights the companies nav link", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/companies")

    assert has_element?(view, "#companies-placeholder")
    assert has_element?(view, "#nav-companies.btn-active")
  end

  test "materials page renders and highlights the materials nav link", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/materials")

    assert has_element?(view, "#materials-placeholder")
    assert has_element?(view, "#nav-materials.btn-active")
  end

  test "nav links navigate between pages", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")

    {:ok, view, _html} =
      view
      |> element("#nav-companies")
      |> render_click()
      |> follow_redirect(conn, ~p"/companies")

    assert has_element?(view, "#companies-placeholder")
  end
end
