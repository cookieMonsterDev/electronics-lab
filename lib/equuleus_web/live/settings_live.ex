defmodule EquuleusWeb.SettingsLive do
  use EquuleusWeb, :live_view

  alias Equuleus.Chat
  alias Equuleus.Config
  alias Equuleus.Database
  alias Equuleus.Desktop.Dialog
  alias Equuleus.LLM
  alias Equuleus.Materials
  alias Equuleus.RAG
  alias Equuleus.Settings
  alias EquuleusWeb.Components.PathPicker
  alias EquuleusWeb.Components.ProviderCard
  alias EquuleusWeb.DatabaseActions
  alias EquuleusWeb.LiveHelpers
  alias EquuleusWeb.LLMErrorMessage

  import EquuleusWeb.Components.ProviderCard, only: [provider_card: 1]
  import EquuleusWeb.Components.SettingsControls

  @materials_dir_picker_id "materials-dir-picker"

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Database.subscribe()

    {:ok,
     socket
     |> assign(page_title: "Settings", testing_backends: MapSet.new())
     |> assign_database_settings()}
  end

  # Everything shown here lives in the active database, so a database switch
  # re-runs these to drop the previous database's values.
  defp assign_database_settings(socket) do
    socket
    |> assign(test_results: %{})
    |> assign(show_preset_modal: false, editing_preset: nil, preset_form: nil)
    |> assign_providers()
    |> assign_backend_pickers()
    |> assign_edgar_settings()
    |> assign_prompt_presets()
    |> assign_data_storage()
    |> assign_general_settings()
  end

  defp assign_general_settings(socket) do
    assign(socket, show_welcome_on_startup: Config.show_welcome_on_startup?())
  end

  defp assign_data_storage(socket) do
    assign(socket,
      desktop?: Config.desktop?(),
      current_database_path: Database.current_path(),
      pending_db_migration: nil,
      pending_db_reembed: nil,
      materials_dir: Materials.materials_dir(),
      pending_materials_dir: nil
    )
  end

  defp assign_providers(socket) do
    providers =
      for name <- LLM.backend_names(), {:ok, module} <- [LLM.backend_module(name)] do
        %{
          name: name,
          module: module,
          spec: module.config_spec(),
          capabilities: module.capabilities(),
          field_values: provider_field_values(module)
        }
      end

    assign(socket, providers: providers)
  end

  # Snapshotting values (instead of letting the card read Config at render)
  # makes the cards re-render when they change, e.g. after a database switch.
  # Secrets are reduced to a "set" marker so they never sit in assigns.
  defp provider_field_values(module) do
    Map.new(module.config_spec(), fn field ->
      value = Config.get(module, field.key)
      value = if field.type == :secret and not is_nil(value), do: "set", else: value
      {to_string(field.key), value}
    end)
  end

  defp assign_backend_pickers(socket) do
    embed_capable_backends =
      for name <- LLM.backend_names(),
          {:ok, module} <- [LLM.backend_module(name)],
          :embeddings in module.capabilities(),
          do: name

    assign(socket,
      active_chat_backend: LLM.default_backend(),
      embed_backend: LLM.embed_backend_name(),
      embed_capable_backends: embed_capable_backends,
      embed_switching: nil,
      pending_embed_switch: nil
    )
  end

  defp assign_edgar_settings(socket) do
    assign(socket,
      edgar_user_agent: Config.get(Equuleus.Edgar, :user_agent, ""),
      scraper_user_agent: Config.get(Equuleus.Scraper, :user_agent, "")
    )
  end

  defp assign_prompt_presets(socket) do
    assign(socket, prompt_presets: Chat.list_prompt_presets())
  end

  @impl true
  def handle_event("save_provider", %{"backend" => backend, "field" => field_params}, socket) do
    case LLM.backend_module(backend) do
      {:ok, module} ->
        Enum.each(module.config_spec(), fn field ->
          save_provider_field(module, field, Map.get(field_params, to_string(field.key)))
        end)

        {:noreply,
         socket
         |> assign_providers()
         |> put_flash(:info, "Saved #{backend} settings.")}

      {:error, :unknown_backend} ->
        {:noreply, put_flash(socket, :error, "Unknown backend: #{backend}")}
    end
  end

  def handle_event("test_connection", %{"backend" => backend}, socket) do
    {:noreply, ProviderCard.start_connection_test(socket, backend)}
  end

  def handle_event("set_active_chat_backend", %{"backend" => backend}, socket) do
    if backend in LLM.backend_names() do
      Settings.put(Config.settings_key(LLM, :default_backend), backend)
      {:noreply, assign(socket, active_chat_backend: backend)}
    else
      {:noreply, put_flash(socket, :error, "Unknown backend: #{backend}")}
    end
  end

  def handle_event("set_embed_backend", %{"backend" => backend}, socket) do
    if backend in socket.assigns.embed_capable_backends do
      # Probe the new backend's embed dimension before switching — a mismatch
      # with `chunk_embeddings` would corrupt vector search.
      {:noreply,
       socket
       |> assign(embed_switching: backend)
       |> start_async({:embed_switch, backend}, fn ->
         RAG.evaluate_embedding_switch(backend)
       end)}
    else
      {:noreply, put_flash(socket, :error, "#{backend} doesn't support embeddings.")}
    end
  end

  def handle_event("confirm_embed_backend_switch", _params, socket) do
    case socket.assigns.pending_embed_switch do
      nil ->
        {:noreply, socket}

      %{backend: backend, model: model, dimension: dimension} ->
        {:noreply, commit_embed_backend_switch(backend, model, dimension, socket)}
    end
  end

  def handle_event("cancel_embed_backend_switch", _params, socket) do
    {:noreply, assign(socket, pending_embed_switch: nil)}
  end

  def handle_event(
        "save_edgar_settings",
        %{"edgar_user_agent" => edgar_user_agent, "scraper_user_agent" => scraper_user_agent},
        socket
      ) do
    Settings.put(Config.settings_key(Equuleus.Edgar, :user_agent), String.trim(edgar_user_agent))

    Settings.put(
      Config.settings_key(Equuleus.Scraper, :user_agent),
      String.trim(scraper_user_agent)
    )

    {:noreply,
     socket
     |> assign(edgar_user_agent: edgar_user_agent, scraper_user_agent: scraper_user_agent)
     |> put_flash(:info, "Saved SEC EDGAR settings.")}
  end

  def handle_event("toggle_show_welcome_on_startup", %{"show" => show}, socket) do
    enabled? = show in ["true", "on", "1"]
    Settings.put("show_welcome_on_startup", enabled?)
    {:noreply, assign(socket, show_welcome_on_startup: enabled?)}
  end

  def handle_event("toggle_show_welcome_on_startup", _params, socket) do
    Settings.put("show_welcome_on_startup", false)
    {:noreply, assign(socket, show_welcome_on_startup: false)}
  end

  def handle_event("open_add_preset_modal", _params, socket) do
    {:noreply, open_preset_modal(socket, nil)}
  end

  def handle_event("open_edit_preset_modal", %{"id" => id}, socket) do
    case Chat.get_prompt_preset(id) do
      nil ->
        {:noreply, put_flash(socket, :error, "That preset no longer exists.")}

      preset ->
        {:noreply, open_preset_modal(socket, preset)}
    end
  end

  def handle_event("close_preset_modal", _params, socket) do
    {:noreply, assign(socket, show_preset_modal: false)}
  end

  def handle_event("save_preset", %{"prompt_preset" => params}, socket) do
    attrs = %{
      name: params["name"],
      description: presence(params["description"]),
      content: params["content"]
    }

    result =
      case socket.assigns.editing_preset do
        nil ->
          Chat.create_prompt_preset(attrs)

        %{id: id} ->
          case Chat.get_prompt_preset(id) do
            nil -> {:error, :not_found}
            preset -> Chat.update_prompt_preset(preset, attrs)
          end
      end

    case result do
      {:ok, _preset} ->
        {:noreply,
         socket
         |> assign(show_preset_modal: false)
         |> assign_prompt_presets()
         |> put_flash(:info, "Saved prompt preset.")}

      {:error, :not_found} ->
        {:noreply, put_flash(socket, :error, "That preset no longer exists.")}

      {:error, changeset} ->
        {:noreply, assign(socket, preset_form: to_form(changeset))}
    end
  end

  def handle_event("set_default_preset", %{"id" => id}, socket) do
    case Chat.get_prompt_preset(id) do
      nil ->
        {:noreply, put_flash(socket, :error, "That preset no longer exists.")}

      preset ->
        case Chat.set_default_prompt_preset(preset) do
          {:ok, _preset} ->
            {:noreply, assign_prompt_presets(socket)}

          {:error, _reason} ->
            {:noreply, put_flash(socket, :error, "Couldn't set default preset.")}
        end
    end
  end

  def handle_event("delete_preset", %{"id" => id}, socket) do
    case Chat.get_prompt_preset(id) do
      nil ->
        {:noreply, put_flash(socket, :error, "That preset no longer exists.")}

      preset ->
        {:ok, _} = Chat.delete_prompt_preset(preset)
        {:noreply, assign_prompt_presets(socket)}
    end
  end

  def handle_event("create_database", _params, socket) do
    {:noreply, DatabaseActions.create_via_dialog(socket)}
  end

  def handle_event("open_database", _params, socket) do
    {:noreply, DatabaseActions.open_via_dialog(socket)}
  end

  def handle_event("reveal_database", _params, socket) do
    case Database.reveal_in_file_manager(socket.assigns.current_database_path) do
      :ok ->
        {:noreply, socket}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "Couldn't reveal the database file.")}
    end
  end

  def handle_event("confirm_db_migration", _params, socket) do
    {:noreply, DatabaseActions.confirm_migration(socket)}
  end

  def handle_event("cancel_db_migration", _params, socket) do
    {:noreply, assign(socket, pending_db_migration: nil)}
  end

  def handle_event("confirm_db_reembed", _params, socket) do
    case socket.assigns.pending_db_reembed do
      nil ->
        {:noreply, socket}

      %{backend: backend, model: model, dimension: dimension} ->
        case RAG.switch_embedding_dimension(backend, model, dimension) do
          :ok ->
            {:noreply,
             socket
             |> assign(pending_db_reembed: nil)
             |> put_flash(:info, "Re-embedding queued to match the current embedding backend.")}

          {:error, reason} ->
            {:noreply,
             socket
             |> assign(pending_db_reembed: nil)
             |> put_flash(
               :error,
               "Couldn't switch the embedding backend: #{LLMErrorMessage.format(reason)}"
             )}
        end
    end
  end

  def handle_event("cancel_db_reembed", _params, socket) do
    {:noreply, assign(socket, pending_db_reembed: nil)}
  end

  def handle_event("choose_materials_dir", _params, socket) do
    case Dialog.open_directory(title: "Choose materials directory") do
      {:ok, path} ->
        {:noreply, set_pending_materials_dir(socket, path)}

      :cancelled ->
        {:noreply, socket}

      {:error, reason} ->
        {:noreply, DatabaseActions.dialog_error(socket, reason)}
    end
  end

  def handle_event("cancel_materials_dir", _params, socket) do
    {:noreply, assign(socket, pending_materials_dir: nil)}
  end

  def handle_event("apply_materials_dir", %{"mode" => mode}, socket) do
    mode = if mode == "move", do: :move, else: :leave

    case socket.assigns.pending_materials_dir do
      nil ->
        {:noreply, socket}

      new_dir ->
        case Materials.change_materials_dir(new_dir, mode) do
          :ok ->
            {:noreply,
             socket
             |> assign(materials_dir: Materials.materials_dir(), pending_materials_dir: nil)
             |> put_flash(:info, materials_dir_flash(mode))}

          {:error, _reason} ->
            {:noreply,
             put_flash(
               socket,
               :error,
               "Couldn't move the existing files — the materials directory was left unchanged."
             )}
        end
    end
  end

  defp apply_embed_switch_evaluation(socket, backend, evaluation) do
    case evaluation do
      {:ok, :no_conflict, %{model: model, dimension: dimension}} ->
        commit_embed_backend_switch(backend, model, dimension, socket)

      {:ok, :needs_reembed, pending} ->
        assign(socket, pending_embed_switch: pending)

      {:error, reason} ->
        put_flash(
          socket,
          :error,
          "Couldn't determine #{backend}'s embedding dimension: #{LLMErrorMessage.format(reason)}"
        )
    end
  end

  defp open_preset_modal(socket, preset) do
    assign(socket,
      show_preset_modal: true,
      editing_preset: preset,
      preset_form: to_form(Chat.change_prompt_preset(preset || %Chat.PromptPreset{}))
    )
  end

  defp commit_embed_backend_switch(backend, model, dimension, socket) do
    case RAG.switch_embedding_dimension(backend, model, dimension) do
      :ok ->
        Settings.put(Config.settings_key(LLM, :embed_backend), backend)

        socket
        |> assign(embed_backend: backend, pending_embed_switch: nil)
        |> put_flash(:info, "Switched the active embedding backend to #{backend}.")

      {:error, reason} ->
        socket
        |> assign(pending_embed_switch: nil)
        |> put_flash(
          :error,
          "Couldn't switch the embedding backend: #{LLMErrorMessage.format(reason)}"
        )
    end
  end

  @impl true
  def handle_async({:test_connection, backend}, result, socket) do
    {:noreply, ProviderCard.put_connection_test_result(socket, backend, result)}
  end

  # Only the most recent pick counts: an earlier, slower evaluation (or one
  # started against a database that has since been switched away) is dropped.
  def handle_async({:embed_switch, backend}, _result, socket)
      when backend != socket.assigns.embed_switching,
      do: {:noreply, socket}

  def handle_async({:embed_switch, backend}, result, socket) do
    {:noreply,
     socket
     |> assign(embed_switching: nil)
     |> apply_embed_switch_evaluation(backend, LiveHelpers.async_result(result))}
  end

  @impl true
  def handle_info({:path_selected, "create-database-picker", path}, socket) do
    {:noreply, DatabaseActions.create(socket, path)}
  end

  def handle_info({:path_selected, "open-database-picker", path}, socket) do
    {:noreply, DatabaseActions.open(socket, path)}
  end

  def handle_info({:path_selected, @materials_dir_picker_id, path}, socket) do
    {:noreply, set_pending_materials_dir(socket, path)}
  end

  def handle_info({:database_switched, path}, socket) do
    {:noreply,
     socket
     |> assign_database_settings()
     |> assign(current_database_path: path)
     |> check_embedding_conflict()}
  end

  def handle_info(_msg, socket), do: {:noreply, socket}

  # After a DB switch, offer re-embed if committed dimension conflicts with
  # the active embedding backend.
  defp check_embedding_conflict(socket) do
    case RAG.check_database_embedding_conflict() do
      :ok ->
        socket

      {:needs_reembed, pending} ->
        assign(socket, pending_db_reembed: pending)

      {:error, reason} ->
        put_flash(
          socket,
          :error,
          "Switched database, but couldn't verify its embedding dimension (#{LLMErrorMessage.format(reason)}). " <>
            "Vector search may be inconsistent until you re-embed."
        )
    end
  end

  defp set_pending_materials_dir(socket, path) do
    new_dir = Path.expand(String.trim(path))

    if new_dir == socket.assigns.materials_dir do
      put_flash(socket, :info, "That's already the current materials directory.")
    else
      assign(socket, pending_materials_dir: new_dir)
    end
  end

  defp materials_dir_flash(:move), do: "Moved materials and updated the directory."

  defp materials_dir_flash(:leave),
    do: "Updated the materials directory (existing files left in place)."

  defp save_provider_field(_module, _field, nil), do: :ok
  defp save_provider_field(_module, _field, ""), do: :ok

  defp save_provider_field(module, %{type: :secret} = field, value) do
    Settings.put_secret(Config.settings_key(module, field.key), String.trim(value))
  end

  defp save_provider_field(module, field, value) do
    Settings.put(Config.settings_key(module, field.key), String.trim(value))
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} active_tab={:settings}>
      <.header>
        Settings
        <:subtitle>Configure AI providers, SEC EDGAR access, and prompt presets.</:subtitle>
      </.header>

      <section class="mb-10">
        <h2 class="mb-1 text-sm font-semibold uppercase tracking-wide text-base-content/55">
          General
        </h2>
        <p class="mb-4 text-sm text-base-content/65">
          First-run setup and startup preferences.
        </p>

        <.panel class="max-w-2xl space-y-3 p-4">
          <form id="show-welcome-form" phx-change="toggle_show_welcome_on_startup">
            <label class="flex cursor-pointer items-center gap-2">
              <input
                type="checkbox"
                id="show-welcome-on-startup"
                name="show"
                value="true"
                checked={@show_welcome_on_startup}
                class="checkbox checkbox-sm"
              />
              <span class="text-sm">Show the setup guide on startup</span>
            </label>
          </form>

          <.link
            id="rerun-setup-guide"
            navigate={~p"/welcome"}
            class="btn btn-sm"
          >
            Re-run setup guide
          </.link>
        </.panel>
      </section>

      <section class="mb-10">
        <h2 class="mb-1 text-sm font-semibold uppercase tracking-wide text-base-content/55">
          AI Providers
        </h2>
        <p class="mb-4 text-sm text-base-content/65">
          Configure each backend and pick the ones used for chat and embeddings.
        </p>

        <.backend_pickers
          class="mb-4 max-w-4xl"
          active_chat_backend={@active_chat_backend}
          embed_backend={@embed_backend}
          embed_capable_backends={@embed_capable_backends}
          embed_switching={@embed_switching}
        />

        <div class="grid gap-4 sm:grid-cols-2">
          <.provider_card
            :for={provider <- @providers}
            name={provider.name}
            module={provider.module}
            spec={provider.spec}
            capabilities={provider.capabilities}
            field_values={provider.field_values}
            test_result={@test_results[provider.name]}
            testing={MapSet.member?(@testing_backends, provider.name)}
          />
        </div>
      </section>

      <section class="mb-10">
        <h2 class="mb-1 text-sm font-semibold uppercase tracking-wide text-base-content/55">
          Data & Storage
        </h2>
        <p class="mb-4 text-sm text-base-content/65">
          Your data lives in a SQLite database file on this machine. Create a new one, or open an
          existing database to switch to it.
        </p>

        <.panel id="database-settings" class="max-w-4xl p-4">
          <h3 class="mb-2 font-semibold">Database</h3>

          <div class="mb-3 text-sm">
            <span class="text-base-content/65">Current database file:</span>
            <code id="current-database-path" class="ml-1 break-all">{@current_database_path}</code>
          </div>

          <.database_controls
            desktop?={@desktop?}
            current_database_path={@current_database_path}
            reveal
          />
        </.panel>
        <.panel id="materials-settings" class="mt-4 max-w-4xl p-4">
          <h3 class="mb-1 font-semibold">Materials</h3>
          <p class="mb-3 text-sm text-base-content/65">
            Uploaded books, articles, and notes are stored here.
          </p>

          <div class="mb-3 text-sm">
            <span class="text-base-content/60">Current directory:</span>
            <code id="materials-dir-current" class="ml-1 break-all">{@materials_dir}</code>
          </div>

          <button
            :if={@desktop?}
            id="choose-materials-dir"
            type="button"
            class="btn btn-sm"
            phx-click="choose_materials_dir"
          >
            <.icon name="hero-folder-open" class="size-4" /> Choose directory…
          </button>

          <.live_component
            :if={!@desktop?}
            module={PathPicker}
            id="materials-dir-picker"
            label="New materials directory"
            value={@materials_dir}
            placeholder="/path/to/materials"
            button_label="Choose"
          />

          <div
            :if={@pending_materials_dir}
            id="materials-dir-pending"
            class="mt-4 rounded-xl border border-warning/40 bg-warning/10 p-3"
          >
            <p class="mb-2 text-sm">
              Move materials to <code class="break-all">{@pending_materials_dir}</code>?
            </p>
            <div class="flex flex-wrap gap-2">
              <button
                id="apply-materials-dir-move"
                type="button"
                class="btn btn-sm btn-primary"
                phx-click="apply_materials_dir"
                phx-value-mode="move"
              >
                Move existing files
              </button>
              <button
                id="apply-materials-dir-leave"
                type="button"
                class="btn btn-sm"
                phx-click="apply_materials_dir"
                phx-value-mode="leave"
              >
                Leave files in place
              </button>
              <button
                id="cancel-materials-dir"
                type="button"
                class="btn btn-sm btn-ghost"
                phx-click="cancel_materials_dir"
              >
                Cancel
              </button>
            </div>
            <p class="mt-2 text-xs text-base-content/60">
              "Move" copies each file to the new directory and verifies it before deleting the
              original. "Leave in place" keeps existing files where they are; new uploads go to the
              new directory.
            </p>
          </div>
        </.panel>
      </section>

      <section class="mb-10">
        <h2 class="mb-1 text-sm font-semibold uppercase tracking-wide text-base-content/55">
          SEC EDGAR
        </h2>
        <p class="mb-4 text-sm text-base-content/65">
          SEC's fair-access policy requires a descriptive user agent (app name + a real contact)
          on every request, so EDGAR can reach you instead of just blocking the traffic if it
          ever needs throttling.
        </p>

        <.panel class="max-w-2xl p-4">
          <form id="edgar-settings-form" phx-submit="save_edgar_settings" class="space-y-3">
            <label class="fieldset block">
              <span class="label mb-1">EDGAR contact / user agent</span>
              <input
                type="text"
                id="edgar-user-agent"
                name="edgar_user_agent"
                value={@edgar_user_agent}
                class="input w-full"
              />
            </label>
            <label class="fieldset block">
              <span class="label mb-1">Scraper user agent</span>
              <input
                type="text"
                id="scraper-user-agent"
                name="scraper_user_agent"
                value={@scraper_user_agent}
                class="input w-full"
              />
            </label>
            <.button id="save-edgar-settings" phx-disable-with="Saving…">Save</.button>
          </form>
        </.panel>
      </section>

      <section>
        <div class="mb-4 flex items-start justify-between gap-4">
          <div>
            <h2 class="mb-1 text-sm font-semibold uppercase tracking-wide text-base-content/55">
              Prompts
            </h2>
            <p class="text-sm text-base-content/65">
              Reusable system prompts / scenarios for new conversations.
            </p>
          </div>
          <.button id="add-preset-button" variant="primary" phx-click="open_add_preset_modal">
            <.icon name="hero-plus" class="size-4" /> New preset
          </.button>
        </div>

        <.empty_state :if={@prompt_presets == []} id="prompt-presets-empty">
          No prompt presets yet. Create one to reuse a system prompt across conversations.
        </.empty_state>

        <div :if={@prompt_presets != []} class="overflow-x-auto">
          <table class="table table-sm table-zebra">
            <thead>
              <tr>
                <th>Name</th>
                <th>Description</th>
                <th>Default</th>
                <th><span class="sr-only">Actions</span></th>
              </tr>
            </thead>
            <tbody id="prompt-presets">
              <tr :for={preset <- @prompt_presets} id={"prompt-preset-#{preset.id}"}>
                <td>{preset.name}</td>
                <td>{preset.description}</td>
                <td>
                  <.status_badge :if={preset.is_default} tone={:success}>default</.status_badge>
                </td>
                <td class="whitespace-nowrap">
                  <button
                    :if={!preset.is_default}
                    class="btn btn-ghost btn-sm"
                    phx-click="set_default_preset"
                    phx-value-id={preset.id}
                  >
                    Set default
                  </button>
                  <button
                    class="btn btn-ghost btn-sm"
                    phx-click="open_edit_preset_modal"
                    phx-value-id={preset.id}
                  >
                    Edit
                  </button>
                  <button
                    class="btn btn-ghost btn-sm text-error"
                    phx-click="delete_preset"
                    phx-value-id={preset.id}
                    data-confirm={"Permanently delete #{preset.name}?"}
                  >
                    Delete
                  </button>
                </td>
              </tr>
            </tbody>
          </table>
        </div>
      </section>

      <.modal
        id="preset-modal"
        open={@show_preset_modal}
        on_cancel={JS.push("close_preset_modal")}
      >
        <:title>{if @editing_preset, do: "Edit preset", else: "New preset"}</:title>

        <.form
          :if={@preset_form}
          for={@preset_form}
          id="preset-form"
          phx-submit="save_preset"
          class="mt-4 space-y-1"
        >
          <.input field={@preset_form[:name]} id="preset-name" label="Name" required />
          <.input
            field={@preset_form[:description]}
            id="preset-description"
            label="Description (optional)"
          />
          <.input
            field={@preset_form[:content]}
            id="preset-content"
            type="textarea"
            label="Prompt content"
            rows="6"
            required
          />

          <div class="modal-action">
            <button
              id="close-preset-modal"
              type="button"
              class="btn btn-sm"
              phx-click="close_preset_modal"
            >
              Cancel
            </button>
            <.button id="submit-preset" phx-disable-with="Saving…">Save</.button>
          </div>
        </.form>
      </.modal>

      <.modal
        id="embed-dimension-modal"
        open={!!@pending_embed_switch}
        on_cancel={JS.push("cancel_embed_backend_switch")}
      >
        <:title>Re-embedding required</:title>
        <p :if={@pending_embed_switch} class="py-2 text-sm">
          Switching to <span class="font-semibold capitalize">{@pending_embed_switch.backend}</span>
          <span :if={
            @pending_embed_switch.info.old_dimension != @pending_embed_switch.info.new_dimension
          }>
            changes the embedding dimension from
            <span class="font-semibold">{@pending_embed_switch.info.old_dimension}</span>
            to <span class="font-semibold">{@pending_embed_switch.info.new_dimension}</span>.
          </span>
          <span :if={
            @pending_embed_switch.info.old_dimension == @pending_embed_switch.info.new_dimension
          }>
            uses a different embedding model, so the stored vectors no longer match it.
          </span>
          <span class="font-semibold">{@pending_embed_switch.info.chunk_count}</span>
          existing chunk(s) will need to be re-embedded before they're searchable again.
        </p>
        <:actions>
          <button
            id="cancel-embed-backend-switch"
            type="button"
            class="btn btn-sm"
            phx-click="cancel_embed_backend_switch"
          >
            Cancel
          </button>
          <.button
            id="confirm-embed-backend-switch"
            variant="primary"
            phx-click="confirm_embed_backend_switch"
            phx-disable-with="Switching…"
          >
            Switch and re-embed
          </.button>
        </:actions>
      </.modal>

      <.db_migration_modal pending={@pending_db_migration} />

      <.modal
        id="db-reembed-modal"
        open={!!@pending_db_reembed}
        on_cancel={JS.push("cancel_db_reembed")}
      >
        <:title>Re-embedding required</:title>
        <p :if={@pending_db_reembed} class="py-2 text-sm">
          This database's embeddings were created at
          <span class="font-semibold">{@pending_db_reembed.info.old_dimension}</span>
          dimensions, but the active embedding backend
          (<span class="font-semibold capitalize">{@pending_db_reembed.backend}</span>) produces <span class="font-semibold">{@pending_db_reembed.info.new_dimension}</span>-dimension
          vectors. <span class="font-semibold">{@pending_db_reembed.info.chunk_count}</span>
          existing chunk(s) must be re-embedded before vector search works again.
        </p>
        <:actions>
          <button
            id="cancel-db-reembed"
            type="button"
            class="btn btn-sm"
            phx-click="cancel_db_reembed"
          >
            Cancel
          </button>
          <.button id="confirm-db-reembed" variant="primary" phx-click="confirm_db_reembed">
            Re-embed now
          </.button>
        </:actions>
      </.modal>
    </Layouts.app>
    """
  end
end
