defmodule EquuleusWeb.Components.PathPickerTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias EquuleusWeb.Components.PathPicker

  describe "rendering" do
    test "renders an input seeded with the given value" do
      html =
        render_component(PathPicker, %{
          id: "db-picker",
          label: "Database file",
          value: "/tmp/equuleus.db",
          placeholder: "/tmp/default.db"
        })

      assert html =~ ~s(id="db-picker")
      assert html =~ ~s(id="db-picker-input")
      assert html =~ "Database file"
      assert html =~ ~s(value="/tmp/equuleus.db")
      assert html =~ ~s(placeholder="/tmp/default.db")
      assert html =~ "Use this path"
    end

    test "renders without a label when none is given" do
      html = render_component(PathPicker, %{id: "materials-picker"})

      refute html =~ "<label"
      assert html =~ ~s(value="")
    end

    test "honors a custom button label" do
      html =
        render_component(PathPicker, %{id: "dir-picker", button_label: "Pick this folder"})

      assert html =~ "Pick this folder"
      refute html =~ "Use this path"
    end
  end

  describe "handle_event/3" do
    defp socket(assigns) do
      %Phoenix.LiveView.Socket{assigns: Map.merge(%{__changed__: %{}}, assigns)}
    end

    test "\"change\" updates the in-progress path without notifying the parent" do
      {:ok, socket} = PathPicker.update(%{id: "db-picker", value: ""}, socket(%{}))

      {:noreply, socket} = PathPicker.handle_event("change", %{"path" => "/tmp/new.db"}, socket)

      assert socket.assigns.path == "/tmp/new.db"
      refute_receive {:path_selected, _id, _path}
    end

    test "\"choose\" trims the path and notifies the parent LiveView process" do
      {:ok, socket} = PathPicker.update(%{id: "materials-picker", value: ""}, socket(%{}))

      {:noreply, socket} =
        PathPicker.handle_event("choose", %{"path" => "  /tmp/materials  "}, socket)

      assert socket.assigns.path == "/tmp/materials"
      assert_receive {:path_selected, "materials-picker", "/tmp/materials"}
    end

    test "update/2 only seeds :path from :value on first mount, not on later re-renders" do
      {:ok, socket} = PathPicker.update(%{id: "db-picker", value: "/tmp/first.db"}, socket(%{}))
      assert socket.assigns.path == "/tmp/first.db"

      {:noreply, socket} =
        PathPicker.handle_event("change", %{"path" => "/tmp/edited-by-user.db"}, socket)

      # Parent re-renders with a different :value (e.g. an unrelated
      # assign changed) — the in-progress edit must survive.
      {:ok, socket} = PathPicker.update(%{id: "db-picker", value: "/tmp/second.db"}, socket)

      assert socket.assigns.path == "/tmp/edited-by-user.db"
    end
  end
end
