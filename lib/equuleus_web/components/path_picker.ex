defmodule EquuleusWeb.Components.PathPicker do
  @moduledoc """
  Web-mode fallback for `Equuleus.Desktop.Dialog` — a text input plus a
  "Use this path" button when `Equuleus.Config.desktop?/0` is false.
  Browsers can't expose a real filesystem path via `<input type="file">`,
  so the user types or pastes the path. Collects a string only; validation
  is the caller's job.

  ## Usage

      <.live_component
        module={EquuleusWeb.Components.PathPicker}
        id="materials-dir-picker"
        label="Materials directory"
        value={@materials_dir}
        placeholder="/Users/you/Documents/Equuleus"
      />

  ## Attrs

    * `:id` (required) — LiveComponent id.
    * `:label` — optional label above the input.
    * `:value` — seed path; read once on first render, then owned by the
      component so later parent re-renders don't clobber typing.
    * `:placeholder` — optional placeholder.
    * `:button_label` — defaults to "Use this path".

  ## Result

  Confirm sends `{:path_selected, id, path}` to the parent LiveView:

      def handle_info({:path_selected, "materials-dir-picker", path}, socket) do
        # ...validate/persist `path`...
        {:noreply, socket}
      end
  """

  use EquuleusWeb, :live_component

  @impl true
  def update(assigns, socket) do
    socket =
      socket
      |> assign(assigns)
      |> assign_new(:label, fn -> nil end)
      |> assign_new(:placeholder, fn -> nil end)
      |> assign_new(:button_label, fn -> "Use this path" end)
      |> assign_new(:path, fn -> Map.get(assigns, :value, "") end)

    {:ok, socket}
  end

  @impl true
  def handle_event("change", %{"path" => path}, socket) do
    {:noreply, assign(socket, :path, path)}
  end

  def handle_event("choose", %{"path" => path}, socket) do
    path = String.trim(path)
    send(self(), {:path_selected, socket.assigns.id, path})
    {:noreply, assign(socket, :path, path)}
  end

  attr :id, :string, required: true
  attr :label, :string, default: nil
  attr :value, :string, default: ""
  attr :placeholder, :string, default: nil
  attr :button_label, :string, default: "Use this path"

  @impl true
  def render(assigns) do
    ~H"""
    <div id={@id} class="flex flex-col gap-1">
      <label :if={@label} for={@id <> "-input"} class="label">{@label}</label>
      <form
        id={@id <> "-form"}
        phx-change="change"
        phx-submit="choose"
        phx-target={@myself}
        class="flex gap-2"
      >
        <input
          type="text"
          id={@id <> "-input"}
          name="path"
          value={@path}
          placeholder={@placeholder}
          class="w-full input"
        />
        <button type="submit" class="btn btn-sm shrink-0">{@button_label}</button>
      </form>
    </div>
    """
  end
end
