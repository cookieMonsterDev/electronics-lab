defmodule EquuleusWeb.CoreComponentsTest do
  use EquuleusWeb.ConnCase, async: true

  import Phoenix.Component
  import Phoenix.LiveViewTest
  import EquuleusWeb.CoreComponents

  test "status_badge renders tone variants" do
    assigns = %{}

    html =
      rendered_to_string(~H"""
      <.status_badge tone={:success}>ready</.status_badge>
      """)

    assert html =~ "badge-success"
    assert html =~ "ready"
  end

  test "modal renders title and open attribute" do
    assigns = %{}

    html =
      rendered_to_string(~H"""
      <.modal id="demo-modal" open={true}>
        <:title>Confirm</:title>
        <p>Body</p>
      </.modal>
      """)

    assert html =~ ~s(id="demo-modal")
    assert html =~ "Confirm"
    assert html =~ "Body"
  end

  test "sortable_th renders the active sort indicator" do
    assigns = %{}

    html =
      rendered_to_string(~H"""
      <.sortable_th field={:name} label="Name" sort_by={:name} sort_dir={:asc} />
      """)

    assert html =~ "Name"
    assert html =~ "▲"
    assert html =~ ~s(phx-click="toggle_sort")
  end

  test "empty_state renders id and content" do
    assigns = %{}

    html =
      rendered_to_string(~H"""
      <.empty_state id="empty-demo">Nothing here</.empty_state>
      """)

    assert html =~ ~s(id="empty-demo")
    assert html =~ "Nothing here"
  end

  test "loading_indicator includes status role and label" do
    assigns = %{}

    html =
      rendered_to_string(~H"""
      <.loading_indicator id="loading-demo" label="Working…" />
      """)

    assert html =~ ~s(id="loading-demo")
    assert html =~ ~s(role="status")
    assert html =~ "Working…"
  end

  test "panel wraps content" do
    assigns = %{}

    html =
      rendered_to_string(~H"""
      <.panel id="panel-demo" class="p-4">Body</.panel>
      """)

    assert html =~ ~s(id="panel-demo")
    assert html =~ "rounded-box"
    assert html =~ "Body"
  end
end
