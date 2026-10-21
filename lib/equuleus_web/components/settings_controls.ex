defmodule EquuleusWeb.Components.SettingsControls do
  @moduledoc """
  Configuration controls shared by Settings and the onboarding wizard.
  Like `EquuleusWeb.Components.ProviderCard`, events go to the parent
  LiveView (no phx-target) so each host decides whether to persist
  immediately or keep a draft. Database events are meant to be routed to
  `EquuleusWeb.DatabaseActions`.
  """
  use EquuleusWeb, :html

  alias Equuleus.LLM
  alias EquuleusWeb.Components.PathPicker

  @doc """
  "Active chat backend" radios (`set_active_chat_backend`) and the
  "Active embedding backend" select (`set_embed_backend`).
  """
  attr :active_chat_backend, :string, required: true
  attr :embed_backend, :string, required: true
  attr :embed_capable_backends, :list, required: true

  attr :embed_switching, :string,
    default: nil,
    doc: "backend whose embedding switch is being checked; disables the picker meanwhile"

  attr :class, :any, default: nil

  def backend_pickers(assigns) do
    ~H"""
    <div class={["grid gap-4 sm:grid-cols-2", @class]}>
      <.panel class="p-4">
        <h3 class="mb-2 font-semibold">Active chat backend</h3>
        <form phx-change="set_active_chat_backend" id="active-chat-backend-form">
          <div :for={name <- LLM.backend_names()} class="mb-1 flex items-center gap-2">
            <input
              type="radio"
              id={"active-chat-backend-#{name}"}
              name="backend"
              value={name}
              checked={name == @active_chat_backend}
              class="radio radio-sm"
            />
            <label for={"active-chat-backend-#{name}"} class="capitalize">{name}</label>
          </div>
        </form>
      </.panel>

      <.panel class="p-4">
        <h3 class="mb-2 font-semibold">Active embedding backend</h3>
        <form phx-change="set_embed_backend" id="embed-backend-form">
          <label for="embed-backend-picker" class="sr-only">Embedding backend</label>
          <select
            id="embed-backend-picker"
            name="backend"
            class="select w-full"
            disabled={@embed_switching != nil}
          >
            <option
              :for={name <- @embed_capable_backends}
              value={name}
              selected={name == (@embed_switching || @embed_backend)}
            >
              {name}
            </option>
          </select>
        </form>
        <.loading_indicator
          :if={@embed_switching}
          id="embed-backend-checking"
          class="mt-2"
          label={"Checking #{@embed_switching}'s embedding dimension…"}
        />
      </.panel>
    </div>
    """
  end

  @doc """
  Create / open database controls: native dialog buttons on desktop
  (`create_database`, `open_database`, optionally `reveal_database`), typed
  path pickers in web mode (`{:path_selected, "create-database-picker" |
  "open-database-picker", path}`).
  """
  attr :desktop?, :boolean, required: true
  attr :current_database_path, :string, required: true
  attr :reveal, :boolean, default: false, doc: "show the \"Reveal in file manager\" button"

  def database_controls(assigns) do
    ~H"""
    <div :if={@desktop?} class="flex flex-wrap gap-2">
      <.button id="create-database-button" phx-click="create_database">
        Create new database…
      </.button>
      <button id="open-database-button" type="button" class="btn btn-sm" phx-click="open_database">
        Open existing database…
      </button>
      <button
        :if={@reveal}
        id="reveal-database-button"
        type="button"
        class="btn btn-sm btn-ghost"
        phx-click="reveal_database"
      >
        <.icon name="hero-folder-open" class="size-4" /> Reveal in file manager
      </button>
    </div>

    <div :if={!@desktop?} class="space-y-3">
      <.live_component
        module={PathPicker}
        id="create-database-picker"
        label="Create new database (full path, .db)"
        placeholder={@current_database_path}
        button_label="Create & switch"
      />
      <.live_component
        module={PathPicker}
        id="open-database-picker"
        label="Open existing database (full path)"
        placeholder={@current_database_path}
        button_label="Open & switch"
      />
    </div>
    """
  end

  @doc "Confirmation before upgrading an opened database (`confirm_db_migration` / `cancel_db_migration`)."
  attr :pending, :map, default: nil, doc: "`%{path: path, count: pending_migrations}` or nil"

  def db_migration_modal(assigns) do
    ~H"""
    <.modal id="db-migration-modal" open={!!@pending} on_cancel={JS.push("cancel_db_migration")}>
      <:title>Upgrade required</:title>
      <p :if={@pending} class="py-2 text-sm">
        This database has <span class="font-semibold">{@pending.count}</span>
        pending migration(s) and will be upgraded to the current schema. A backup copy will be
        made next to it first, so nothing is lost if the upgrade goes wrong.
      </p>
      <:actions>
        <button
          id="cancel-db-migration"
          type="button"
          class="btn btn-sm"
          phx-click="cancel_db_migration"
        >
          Cancel
        </button>
        <.button id="confirm-db-migration" variant="primary" phx-click="confirm_db_migration">
          Back up and upgrade
        </.button>
      </:actions>
    </.modal>
    """
  end
end
