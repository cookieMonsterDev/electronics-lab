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

  @materials_dir_picker_id "materials-dir-picker"

  @impl true
  def mount(_params, _session, socket) do
    # The Data & Storage section reacts to database switches (its own and
    # any future ones) via the `Equuleus.Database` PubSub contract.
    if connected?(socket), do: Database.subscribe()

    {:ok,
     socket
     |> assign(page_title: "Settings")
     |> assign(test_results: %{})
     |> assign(show_preset_modal: false, editing_preset: nil)
     |> assign_providers()
     |> assign_backend_pickers()
     |> assign_edgar_settings()
     |> assign_prompt_presets()
     |> assign_data_storage()}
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
          capabilities: module.capabilities()
        }
      end

    assign(socket, providers: providers)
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

  # --- AI providers -------------------------------------------------------

  @impl true
  def handle_event("save_provider", %{"backend" => backend, "field" => field_params}, socket) do
    case LLM.backend_module(backend) do
      {:ok, module} ->
        Enum.each(module.config_spec(), fn field ->
          save_provider_field(module, field, Map.get(field_params, to_string(field.key)))
        end)

        {:noreply, put_flash(socket, :info, "Saved #{backend} settings.")}

      {:error, :unknown_backend} ->
        {:noreply, put_flash(socket, :error, "Unknown backend: #{backend}")}
    end
  end

  def handle_event("test_connection", %{"backend" => backend}, socket) do
    case LLM.backend_module(backend) do
      {:ok, module} ->
        result = module.test_connection([])
        test_results = Map.put(socket.assigns.test_results, backend, result)
        {:noreply, assign(socket, test_results: test_results)}

      {:error, :unknown_backend} ->
        {:noreply, put_flash(socket, :error, "Unknown backend: #{backend}")}
    end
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
      attempt_embed_backend_switch(backend, socket)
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

  # --- SEC EDGAR -----------------------------------------------------------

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

  # --- Prompt presets --------------------------------------------------------

  def handle_event("open_add_preset_modal", _params, socket) do
    {:noreply, assign(socket, show_preset_modal: true, editing_preset: nil)}
  end

  def handle_event("open_edit_preset_modal", %{"id" => id}, socket) do
    {:noreply,
     assign(socket, show_preset_modal: true, editing_preset: Chat.get_prompt_preset!(id))}
  end

  def handle_event("close_preset_modal", _params, socket) do
    {:noreply, assign(socket, show_preset_modal: false)}
  end

  def handle_event("save_preset", %{"name" => name, "content" => content} = params, socket) do
    attrs = %{name: name, description: presence(params["description"]), content: content}

    result =
      case presence(params["preset_id"]) do
        nil -> Chat.create_prompt_preset(attrs)
        id -> Chat.update_prompt_preset(Chat.get_prompt_preset!(id), attrs)
      end

    case result do
      {:ok, _preset} ->
        {:noreply,
         socket
         |> assign(show_preset_modal: false)
         |> assign_prompt_presets()
         |> put_flash(:info, "Saved prompt preset.")}

      {:error, changeset} ->
        {:noreply, put_flash(socket, :error, "Couldn't save preset: #{error_summary(changeset)}")}
    end
  end

  def handle_event("set_default_preset", %{"id" => id}, socket) do
    preset = Chat.get_prompt_preset!(id)

    case Chat.set_default_prompt_preset(preset) do
      {:ok, _preset} ->
        {:noreply, assign_prompt_presets(socket)}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "Couldn't set default preset.")}
    end
  end

  def handle_event("delete_preset", %{"id" => id}, socket) do
    preset = Chat.get_prompt_preset!(id)
    {:ok, _} = Chat.delete_prompt_preset(preset)
    {:noreply, assign_prompt_presets(socket)}
  end

  # --- Data & Storage: database file --------------------------------------

  # Desktop mode: native dialogs. Web mode uses the `PathPicker`
  # LiveComponents below, which arrive as `{:path_selected, id, path}`
  # messages in `handle_info/2`.
  def handle_event("create_database", _params, socket) do
    case Dialog.save_file(
           title: "Create new database",
           extensions: [{"SQLite database", "*.db"}],
           default_path: socket.assigns.current_database_path
         ) do
      {:ok, path} -> do_create_database(path, socket)
      :cancelled -> {:noreply, socket}
      {:error, reason} -> {:noreply, dialog_error(socket, reason)}
    end
  end

  def handle_event("open_database", _params, socket) do
    case Dialog.open_file(
           title: "Open existing database",
           extensions: [{"SQLite database", "*.db"}],
           default_path: socket.assigns.current_database_path
         ) do
      {:ok, path} -> do_open_database(path, socket)
      :cancelled -> {:noreply, socket}
      {:error, reason} -> {:noreply, dialog_error(socket, reason)}
    end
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
    case socket.assigns.pending_db_migration do
      nil ->
        {:noreply, socket}

      %{path: path} ->
        socket = assign(socket, pending_db_migration: nil)

        case Database.backup_for_migration(path) do
          {:ok, _backup} ->
            {:noreply, commit_database_switch(socket, path)}

          {:error, reason} ->
            {:noreply,
             put_flash(
               socket,
               :error,
               "Couldn't back up the database before upgrading: #{inspect(reason)}"
             )}
        end
    end
  end

  def handle_event("cancel_db_migration", _params, socket) do
    {:noreply, assign(socket, pending_db_migration: nil)}
  end

  def handle_event("confirm_db_reembed", _params, socket) do
    case socket.assigns.pending_db_reembed do
      nil ->
        {:noreply, socket}

      %{backend: backend, model: model, dimension: dimension} ->
        RAG.switch_embedding_dimension(backend, model, dimension)

        {:noreply,
         socket
         |> assign(pending_db_reembed: nil)
         |> put_flash(:info, "Re-embedding queued to match the current embedding backend.")}
    end
  end

  def handle_event("cancel_db_reembed", _params, socket) do
    {:noreply, assign(socket, pending_db_reembed: nil)}
  end

  # --- Data & Storage: materials directory --------------------------------

  # Desktop mode: open the native directory chooser.
  def handle_event("choose_materials_dir", _params, socket) do
    case Dialog.open_directory(title: "Choose materials directory") do
      {:ok, path} ->
        {:noreply, set_pending_materials_dir(socket, path)}

      :cancelled ->
        {:noreply, socket}

      {:error, reason} ->
        {:noreply, dialog_error(socket, reason)}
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

  # Switching the embedding backend can silently corrupt vector search if
  # the new backend's embed model has a different vector dimension than
  # what `chunk_embeddings` is currently sized for (e.g. Ollama's
  # 768-dim nomic-embed-text vs. OpenAI's 1536-dim default). Probe the
  # *new* backend's actual dimension before committing to the switch —
  # see `Equuleus.RAG.probe_embedding_dimension/2` — rather than trusting
  # a hardcoded model→dimension table (embed models are free-text config).
  defp attempt_embed_backend_switch(backend, socket) do
    case RAG.probe_embedding_dimension(backend) do
      {:ok, dimension} ->
        {:ok, module} = LLM.backend_module(backend)
        model = Config.get(module, :embed_model)

        case RAG.compare_embedding_dimension(dimension) do
          :ok ->
            {:noreply, commit_embed_backend_switch(backend, model, dimension, socket)}

          {:needs_reembed, info} ->
            pending = %{backend: backend, model: model, dimension: dimension, info: info}
            {:noreply, assign(socket, pending_embed_switch: pending)}
        end

      {:error, reason} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "Couldn't determine #{backend}'s embedding dimension: #{inspect(reason)}"
         )}
    end
  end

  defp commit_embed_backend_switch(backend, model, dimension, socket) do
    RAG.switch_embedding_dimension(backend, model, dimension)
    Settings.put(Config.settings_key(LLM, :embed_backend), backend)

    socket
    |> assign(embed_backend: backend, pending_embed_switch: nil)
    |> put_flash(:info, "Switched the active embedding backend to #{backend}.")
  end

  # --- Data & Storage: helpers --------------------------------------------

  @impl true
  def handle_info({:path_selected, "create-database-picker", path}, socket) do
    do_create_database(path, socket)
  end

  def handle_info({:path_selected, "open-database-picker", path}, socket) do
    do_open_database(path, socket)
  end

  def handle_info({:path_selected, @materials_dir_picker_id, path}, socket) do
    {:noreply, set_pending_materials_dir(socket, path)}
  end

  # The `Equuleus.Database` broadcast contract: fired after any successful
  # switch (this LiveView's own, or a future onboarding/menu switch). We
  # re-read the active path and, since we may now be sitting on a foreign
  # database, check whether its committed embedding dimension conflicts with
  # the active embedding backend and offer a re-embed if so.
  def handle_info({:database_switched, path}, socket) do
    {:noreply,
     socket
     |> assign(current_database_path: path)
     |> check_embedding_conflict()}
  end

  defp do_create_database(path, socket) do
    case Database.create_new(path) do
      :ok ->
        # The `:database_switched` broadcast updates `current_database_path`.
        {:noreply, put_flash(socket, :info, "Created and switched to #{Path.basename(path)}.")}

      {:error, {:restart_failed, _reason}} ->
        {:noreply, put_flash(socket, :error, restart_failed_message(path))}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Couldn't create the database: #{inspect(reason)}.")}
    end
  end

  defp do_open_database(path, socket) do
    case Database.validate_candidate(path) do
      {:ok, %{pending_migrations: []}} ->
        {:noreply, commit_database_switch(socket, path)}

      {:ok, %{pending_migrations: pending}} ->
        {:noreply, assign(socket, pending_db_migration: %{path: path, count: length(pending)})}

      {:error, reason} ->
        {:noreply,
         put_flash(socket, :error, "Can't open that database: #{describe_db_error(reason)}.")}
    end
  end

  defp commit_database_switch(socket, path) do
    case Database.switch_to(path) do
      :ok ->
        # `current_database_path` + the embedding-conflict check happen when
        # the `:database_switched` broadcast comes back to `handle_info/2`.
        put_flash(socket, :info, "Switched to #{Path.basename(path)}.")

      {:error, {:restart_failed, _reason}} ->
        put_flash(socket, :error, restart_failed_message(path))
    end
  end

  # After landing on a (possibly foreign) database, reuse the same
  # probe-and-compare logic the embedding-backend picker uses
  # (`Equuleus.RAG.probe_embedding_dimension/2` +
  # `compare_embedding_dimension/1`) to detect a dimension conflict between
  # the database's committed embeddings and the active embedding backend,
  # and offer the existing re-embed flow. Skipped entirely when the database
  # has no embedded chunks to conflict (e.g. a freshly created one).
  defp check_embedding_conflict(socket) do
    if RAG.chunk_count() > 0 and not is_nil(RAG.committed_embedding()) do
      backend = LLM.embed_backend_name()

      case RAG.probe_embedding_dimension(backend) do
        {:ok, dimension} ->
          case RAG.compare_embedding_dimension(dimension) do
            :ok ->
              socket

            {:needs_reembed, info} ->
              {:ok, module} = LLM.backend_module(backend)
              model = Config.get(module, :embed_model)

              assign(socket,
                pending_db_reembed: %{
                  backend: backend,
                  model: model,
                  dimension: dimension,
                  info: info
                }
              )
          end

        {:error, reason} ->
          put_flash(
            socket,
            :error,
            "Switched database, but couldn't verify its embedding dimension (#{inspect(reason)}). " <>
              "Vector search may be inconsistent until you re-embed."
          )
      end
    else
      socket
    end
  end

  defp dialog_error(socket, reason) do
    put_flash(socket, :error, "Couldn't open the file dialog: #{inspect(reason)}.")
  end

  defp restart_failed_message(path) do
    "Couldn't finish switching automatically. Please restart the app to load #{Path.basename(path)}."
  end

  defp describe_db_error(:not_sqlite), do: "it isn't a SQLite database file"
  defp describe_db_error(:unreadable), do: "the file couldn't be read"
  defp describe_db_error(:integrity_check_failed), do: "it failed SQLite's integrity check"
  defp describe_db_error({:cannot_open, _reason}), do: "SQLite couldn't open it"

  defp describe_db_error({:missing_tables, tables}),
    do: "it's missing expected tables (#{Enum.join(tables, ", ")})"

  defp describe_db_error(other), do: inspect(other)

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

  defp presence(nil), do: nil
  defp presence(""), do: nil
  defp presence(value), do: String.trim(value)

  defp error_summary(changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {msg, opts} ->
      Enum.reduce(opts, msg, fn {key, value}, acc ->
        String.replace(acc, "%{#{key}}", to_string(value))
      end)
    end)
    |> Enum.map_join(", ", fn {field, msgs} -> "#{field} #{Enum.join(msgs, ", ")}" end)
  end

  # --- AI Providers: the generic config_spec-driven card ------------------

  attr :name, :string, required: true
  attr :module, :atom, required: true
  attr :spec, :list, required: true
  attr :capabilities, :list, required: true
  attr :test_result, :any, default: nil

  def provider_card(assigns) do
    ~H"""
    <div id={"provider-card-#{@name}"} class="rounded-box border border-base-200 bg-base-100 p-4">
      <div class="flex items-center justify-between gap-3">
        <h3 class="font-semibold capitalize">{@name}</h3>
        <div class="flex gap-1">
          <span :for={cap <- @capabilities} class="badge badge-sm badge-ghost">{cap}</span>
        </div>
      </div>

      <form
        id={"provider-form-#{@name}"}
        phx-submit="save_provider"
        class="mt-3 space-y-1"
      >
        <input type="hidden" name="backend" value={@name} />
        <.provider_field :for={field <- @spec} field={field} module={@module} name={@name} />

        <div class="mt-2 flex items-center gap-3">
          <.button id={"save-provider-#{@name}"}>Save</.button>
          <button
            type="button"
            id={"test-connection-#{@name}"}
            class="btn btn-sm"
            phx-click="test_connection"
            phx-value-backend={@name}
          >
            Test connection
          </button>
          <.test_result_badge name={@name} result={@test_result} />
        </div>
      </form>
    </div>
    """
  end

  attr :field, :map, required: true
  attr :module, :atom, required: true
  attr :name, :string, required: true

  defp provider_field(assigns) do
    ~H"""
    <label class="fieldset mb-2 block">
      <span class="label mb-1">
        {@field.label}<span :if={@field.required} class="text-error">*</span>
      </span>
      <.provider_input field={@field} module={@module} name={@name} />
    </label>
    """
  end

  attr :field, :map, required: true
  attr :module, :atom, required: true
  attr :name, :string, required: true

  defp provider_input(%{field: %{type: :secret}} = assigns) do
    configured? = provider_field_configured?(assigns.module, assigns.field.key)
    assigns = assign(assigns, :configured?, configured?)

    ~H"""
    <input
      type="password"
      id={"provider-#{@name}-#{@field.key}"}
      name={"field[#{@field.key}]"}
      value=""
      placeholder={if @configured?, do: "•••• (set)", else: ""}
      autocomplete="new-password"
      class="w-full input"
    />
    """
  end

  defp provider_input(%{field: %{type: :select}} = assigns) do
    assigns = assign(assigns, :current, provider_field_value(assigns.module, assigns.field.key))

    ~H"""
    <select id={"provider-#{@name}-#{@field.key}"} name={"field[#{@field.key}]"} class="w-full select">
      <option :for={opt <- @field[:options] || []} value={opt} selected={opt == @current}>
        {opt}
      </option>
    </select>
    """
  end

  defp provider_input(assigns) do
    assigns = assign(assigns, :current, provider_field_value(assigns.module, assigns.field.key))

    ~H"""
    <input
      type="text"
      id={"provider-#{@name}-#{@field.key}"}
      name={"field[#{@field.key}]"}
      value={@current}
      class="w-full input"
    />
    """
  end

  defp provider_field_value(module, key) do
    case Config.get(module, key) do
      nil -> ""
      value -> to_string(value)
    end
  end

  defp provider_field_configured?(module, key), do: !is_nil(Config.get(module, key))

  attr :name, :string, required: true
  attr :result, :any, required: true

  defp test_result_badge(%{result: nil} = assigns), do: ~H""

  defp test_result_badge(%{result: {:ok, info}} = assigns) do
    assigns = assign(assigns, :title, inspect(info))

    ~H"""
    <span
      id={"test-result-#{@name}"}
      class="badge badge-success gap-1"
      title={@title}
      data-result="ok"
    >
      <.icon name="hero-check-circle" class="size-3" /> Connected
    </span>
    """
  end

  defp test_result_badge(%{result: {:error, reason}} = assigns) do
    assigns = assign(assigns, :reason, inspect(reason))

    ~H"""
    <span id={"test-result-#{@name}"} class="badge badge-error gap-1" data-result="error">
      <.icon name="hero-x-circle" class="size-3" /> {@reason}
    </span>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} active_tab={:settings}>
      <.header>
        Settings
        <:subtitle>Configure AI providers, SEC EDGAR access, and prompt presets.</:subtitle>
      </.header>

      <section class="mb-8">
        <h2 class="text-base font-semibold mb-1">AI Providers</h2>
        <p class="text-sm text-base-content/70 mb-4">
          Configure each backend and pick the ones used for chat and embeddings.
        </p>

        <div class="mb-4 grid gap-4 sm:grid-cols-2">
          <div class="rounded-box border border-base-200 bg-base-100 p-4">
            <h3 class="font-semibold mb-2">Active chat backend</h3>
            <form phx-change="set_active_chat_backend" id="active-chat-backend-form">
              <div :for={name <- LLM.backend_names()} class="flex items-center gap-2 mb-1">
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
          </div>

          <div class="rounded-box border border-base-200 bg-base-100 p-4">
            <h3 class="font-semibold mb-2">Active embedding backend</h3>
            <form phx-change="set_embed_backend" id="embed-backend-form">
              <select id="embed-backend-picker" name="backend" class="w-full select">
                <option
                  :for={name <- @embed_capable_backends}
                  value={name}
                  selected={name == @embed_backend}
                >
                  {name}
                </option>
              </select>
            </form>
          </div>
        </div>

        <div class="grid gap-4 sm:grid-cols-2">
          <.provider_card
            :for={provider <- @providers}
            name={provider.name}
            module={provider.module}
            spec={provider.spec}
            capabilities={provider.capabilities}
            test_result={@test_results[provider.name]}
          />
        </div>
      </section>

      <section class="mb-8">
        <h2 class="text-base font-semibold mb-1">Data & Storage</h2>
        <p class="text-sm text-base-content/70 mb-4">
          Your data lives in a SQLite database file on this machine. Create a new one, or open an
          existing database to switch to it.
        </p>

        <div id="database-settings" class="rounded-box border border-base-200 bg-base-100 p-4">
          <h3 class="font-semibold mb-2">Database</h3>

          <div class="mb-3 text-sm">
            <span class="text-base-content/70">Current database file:</span>
            <code id="current-database-path" class="ml-1 break-all">{@current_database_path}</code>
          </div>

          <div :if={@desktop?} class="flex flex-wrap gap-2">
            <.button id="create-database-button" phx-click="create_database">
              Create new database…
            </.button>
            <button
              id="open-database-button"
              type="button"
              class="btn btn-sm"
              phx-click="open_database"
            >
              Open existing database…
            </button>
            <button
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
        </div>
        <div
          id="materials-settings"
          class="mt-4 rounded-box border border-base-200 bg-base-100 p-4 max-w-xl"
        >
          <h3 class="font-semibold mb-1">Materials</h3>
          <p class="text-sm text-base-content/70 mb-3">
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
            class="mt-4 rounded-box border border-warning/40 bg-warning/10 p-3"
          >
            <p class="text-sm mb-2">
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
        </div>
      </section>

      <section class="mb-8">
        <h2 class="text-base font-semibold mb-1">SEC EDGAR</h2>
        <p class="text-sm text-base-content/70 mb-4">
          SEC's fair-access policy requires a descriptive user agent (app name + a real contact)
          on every request, so EDGAR can reach you instead of just blocking the traffic if it
          ever needs throttling.
        </p>

        <form
          id="edgar-settings-form"
          phx-submit="save_edgar_settings"
          class="rounded-box border border-base-200 bg-base-100 p-4 space-y-2 max-w-xl"
        >
          <label class="fieldset block">
            <span class="label mb-1">EDGAR contact / user agent</span>
            <input
              type="text"
              id="edgar-user-agent"
              name="edgar_user_agent"
              value={@edgar_user_agent}
              class="w-full input"
            />
          </label>
          <label class="fieldset block">
            <span class="label mb-1">Scraper user agent</span>
            <input
              type="text"
              id="scraper-user-agent"
              name="scraper_user_agent"
              value={@scraper_user_agent}
              class="w-full input"
            />
          </label>
          <.button id="save-edgar-settings">Save</.button>
        </form>
      </section>

      <section>
        <.header>
          Prompts
          <:subtitle>Reusable system prompts / scenarios for new conversations.</:subtitle>
          <:actions>
            <.button id="add-preset-button" variant="primary" phx-click="open_add_preset_modal">
              <.icon name="hero-plus" class="size-4" /> New preset
            </.button>
          </:actions>
        </.header>

        <table class="table table-zebra">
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
                <span :if={preset.is_default} class="badge badge-success">default</span>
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
      </section>

      <dialog id="preset-modal" class="modal" open={@show_preset_modal}>
        <div class="modal-box">
          <h3 class="text-lg font-semibold">
            {if @editing_preset, do: "Edit preset", else: "New preset"}
          </h3>

          <form id="preset-form" phx-submit="save_preset" class="mt-4 space-y-3">
            <input type="hidden" name="preset_id" value={@editing_preset && @editing_preset.id} />
            <label class="fieldset block">
              <span class="label mb-1">Name</span>
              <input
                type="text"
                id="preset-name"
                name="name"
                required
                value={@editing_preset && @editing_preset.name}
                class="w-full input"
              />
            </label>
            <label class="fieldset block">
              <span class="label mb-1">Description (optional)</span>
              <input
                type="text"
                id="preset-description"
                name="description"
                value={@editing_preset && @editing_preset.description}
                class="w-full input"
              />
            </label>
            <label class="fieldset block">
              <span class="label mb-1">Prompt content</span>
              <textarea
                id="preset-content"
                name="content"
                required
                rows="6"
                class="w-full textarea"
              >{@editing_preset && @editing_preset.content}</textarea>
            </label>

            <div class="modal-action">
              <button
                id="close-preset-modal"
                type="button"
                class="btn btn-sm"
                phx-click="close_preset_modal"
              >
                Cancel
              </button>
              <.button id="submit-preset">Save</.button>
            </div>
          </form>
        </div>
        <button class="modal-backdrop" phx-click="close_preset_modal" aria-label="Close"></button>
      </dialog>

      <dialog id="embed-dimension-modal" class="modal" open={!!@pending_embed_switch}>
        <div class="modal-box">
          <h3 class="text-lg font-semibold">Re-embedding required</h3>
          <p :if={@pending_embed_switch} class="py-2 text-sm">
            Switching to <span class="font-semibold capitalize">{@pending_embed_switch.backend}</span>
            changes the embedding dimension from
            <span class="font-semibold">{@pending_embed_switch.info.old_dimension}</span>
            to <span class="font-semibold">{@pending_embed_switch.info.new_dimension}</span>.
            <span class="font-semibold">{@pending_embed_switch.info.chunk_count}</span>
            existing chunk(s) will need to be re-embedded before they're searchable again.
          </p>

          <div class="modal-action">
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
            >
              Switch and re-embed
            </.button>
          </div>
        </div>
        <button
          class="modal-backdrop"
          phx-click="cancel_embed_backend_switch"
          aria-label="Close"
        ></button>
      </dialog>

      <dialog id="db-migration-modal" class="modal" open={!!@pending_db_migration}>
        <div class="modal-box">
          <h3 class="text-lg font-semibold">Upgrade required</h3>
          <p :if={@pending_db_migration} class="py-2 text-sm">
            This database has <span class="font-semibold">{@pending_db_migration.count}</span>
            pending migration(s) and will be upgraded to the current schema. A backup copy will be
            made next to it first, so nothing is lost if the upgrade goes wrong.
          </p>

          <div class="modal-action">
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
          </div>
        </div>
        <button class="modal-backdrop" phx-click="cancel_db_migration" aria-label="Close"></button>
      </dialog>

      <dialog id="db-reembed-modal" class="modal" open={!!@pending_db_reembed}>
        <div class="modal-box">
          <h3 class="text-lg font-semibold">Re-embedding required</h3>
          <p :if={@pending_db_reembed} class="py-2 text-sm">
            This database's embeddings were created at
            <span class="font-semibold">{@pending_db_reembed.info.old_dimension}</span>
            dimensions, but the active embedding backend
            (<span class="font-semibold capitalize">{@pending_db_reembed.backend}</span>) produces <span class="font-semibold">{@pending_db_reembed.info.new_dimension}</span>-dimension
            vectors. <span class="font-semibold">{@pending_db_reembed.info.chunk_count}</span>
            existing chunk(s) must be re-embedded before vector search works again.
          </p>

          <div class="modal-action">
            <button
              id="cancel-db-reembed"
              type="button"
              class="btn btn-sm"
              phx-click="cancel_db_reembed"
            >
              Not now
            </button>
            <.button id="confirm-db-reembed" variant="primary" phx-click="confirm_db_reembed">
              Re-embed now
            </.button>
          </div>
        </div>
        <button class="modal-backdrop" phx-click="cancel_db_reembed" aria-label="Close"></button>
      </dialog>
    </Layouts.app>
    """
  end
end
