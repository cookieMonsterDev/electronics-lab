defmodule EquuleusWeb.Components.PathPicker do
  @moduledoc """
  Web-mode fallback for `Equuleus.Desktop.Dialog` (Phase 4.1 of
  `docs/improvement-plan.md`) — a plain text input plus a "Use this path"
  button, for callers to render instead of invoking
  `Equuleus.Desktop.Dialog` whenever `Equuleus.Config.desktop?/0` is
  `false`. There's no way to recover a real OS filesystem path from an
  HTML `<input type="file">` in a plain browser (the `File` API only
  exposes a sandboxed filename, not the path an Elixir process could open),
  so unlike the desktop path there's nothing for a literal "Browse…"
  button to actually invoke here — the user types or pastes the path
  directly.

  Deliberately dumb: no directory listing, no autocomplete, no existence
  check. This component only collects and hands back a string; validating
  it (SQLite header check for 4.2's DB picker, creating the directory for
  4.3's materials-dir setting, etc.) is the caller's job. Keeping it this
  generic is what lets 4.2, 4.3, and eventually onboarding (Phase 5) all
  reuse it as-is.

  ## Usage

      <.live_component
        module={EquuleusWeb.Components.PathPicker}
        id="materials-dir-picker"
        label="Materials directory"
        value={@materials_dir}
        placeholder="/Users/you/Documents/Equuleus"
      />

  ## Attrs

    * `:id` (required) — standard LiveComponent id.
    * `:label` — optional label text shown above the input.
    * `:value` — the path to seed the input with. Only read once, on the
      component's first render — after that the component owns the input
      value as the user edits it, so later parent re-renders that pass a
      different `:value` won't clobber in-progress typing.
    * `:placeholder` — optional input placeholder (e.g. a suggested
      default path).
    * `:button_label` — text for the confirm button. Defaults to "Use this
      path".

  ## Result

  Clicking the confirm button (or submitting the form) sends

      send(self(), {:path_selected, id, path})

  to the parent LiveView (`self()` inside a `Phoenix.LiveComponent`
  callback is the parent LiveView's process — this is the standard way for
  a stateful component to hand a result back up without a shared
  behaviour/callback module). `path` is trimmed; `id` is this component's
  `:id` so one LiveView can host more than one picker. Handle it with a
  matching `handle_info/2`:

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
