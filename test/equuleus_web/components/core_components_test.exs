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

  test "an open modal is labelled, traps focus and closes on Escape" do
    assigns = %{}

    html =
      rendered_to_string(~H"""
      <.modal id="demo-modal" open={true} on_cancel={Phoenix.LiveView.JS.push("close")}>
        <:title>Confirm</:title>
        <p>Body</p>
      </.modal>
      """)

    assert html =~ ~s(id="demo-modal")
    assert html =~ ~s(aria-modal="true")
    assert html =~ ~s(aria-labelledby="demo-modal-title")
    assert html =~ ~s(id="demo-modal-title")
    assert html =~ ~s(phx-key="escape")
    assert html =~ ~s(phx-hook="Phoenix.FocusWrap")
    assert html =~ "Body"
  end

  test "a closed modal renders no content or key bindings" do
    assigns = %{}

    html =
      rendered_to_string(~H"""
      <.modal id="demo-modal" open={false} on_cancel={Phoenix.LiveView.JS.push("close")}>
        <:title>Confirm</:title>
        <p>Body</p>
      </.modal>
      """)

    refute html =~ "Body"
    refute html =~ "phx-window-keydown"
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
    assert html =~ "rounded-xl"
    assert html =~ "Body"
  end
end
