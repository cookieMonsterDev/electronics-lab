defmodule EquuleusWeb.OnboardingLive do
  @moduledoc """
  First-run splash / setup wizard at `/welcome` (Phase 5). Wizard drafts live
  in the LiveView until Finish commits them; creating or opening a database
  on the data step still switches immediately (settings then live in the
  opened DB).
  """
  use EquuleusWeb, :live_view

  alias Equuleus.Config
  alias Equuleus.Database
  alias Equuleus.Desktop.Dialog
  alias Equuleus.LLM
  alias Equuleus.LLM.Backend.Ollama
  alias Equuleus.Materials
  alias Equuleus.Materials.TextExtractor
  alias Equuleus.Paths
  alias Equuleus.Settings
  alias EquuleusWeb.Components.PathPicker

  import EquuleusWeb.Components.ProviderCard, only: [provider_card: 1]

  @steps [:welcome, :data, :edgar, :ai, :finish]

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Database.subscribe()

    {:ok,
     socket
     |> assign(page_title: "Welcome")
     |> assign(step: :welcome, steps: @steps)
     |> assign(test_results: %{})
     |> assign(pending_db_migration: nil)
     |> assign(show_welcome_on_startup: false)
     |> assign_providers()
     |> assign_backend_drafts()
     |> assign_data_drafts()
     |> assign_edgar_draft()
     |> assign_detection()}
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

  defp assign_backend_drafts(socket) do
    embed_capable_backends =
      for name <- LLM.backend_names(),
          {:ok, module} <- [LLM.backend_module(name)],
          :embeddings in module.capabilities(),
          do: name

    provider_drafts =
      Map.new(socket.assigns[:providers] || [], fn provider ->
        values =
          Map.new(provider.spec, fn field ->
            {to_string(field.key), draft_field_seed(provider.module, field)}
          end)

        {provider.name, values}
      end)

    assign(socket,
      active_chat_backend: LLM.default_backend(),
      embed_backend: LLM.embed_backend_name(),
      embed_capable_backends: embed_capable_backends,
      provider_drafts: provider_drafts
    )
  end

  defp draft_field_seed(module, %{type: :secret, key: key}) do
    if is_nil(Config.get(module, key)), do: "", else: :__secret_present__
  end

  defp draft_field_seed(module, field) do
    case Config.get(module, field.key) do
      nil -> ""
      value -> to_string(value)
    end
  end

  defp assign_data_drafts(socket) do
    assign(socket,
      desktop?: Config.desktop?(),
      current_database_path: Database.current_path() || Paths.default_database_path(),
      materials_dir_draft: Materials.materials_dir()
    )
  end

  defp assign_edgar_draft(socket) do
    assign(socket,
      edgar_email: "",
      edgar_user_agent: Config.get(Equuleus.Edgar, :user_agent, ""),
      scraper_user_agent: Config.get(Equuleus.Scraper, :user_agent, "")
    )
  end

  defp assign_detection(socket) do
    ollama =
      try do
        Ollama.available?()
      rescue
        e -> {:error, Exception.message(e)}
      catch
        kind, reason -> {:error, {kind, reason}}
      end

    assign(socket,
      pdftotext_available?: TextExtractor.pdftotext_available?(),
      pdftotext_hint: TextExtractor.pdftotext_install_hint(),
      ollama_status: ollama
    )
  end

  # --- Navigation ----------------------------------------------------------

  @impl true
  def handle_event("next_step", _params, socket) do
    {:noreply, assign(socket, step: next_step(socket.assigns.step))}
  end

  def handle_event("prev_step", _params, socket) do
    {:noreply, assign(socket, step: prev_step(socket.assigns.step))}
  end

  def handle_event("skip_step", _params, socket) do
    {:noreply, assign(socket, step: next_step(socket.assigns.step))}
  end

  # --- Data location -------------------------------------------------------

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

  def handle_event("choose_materials_dir", _params, socket) do
    case Dialog.open_directory(title: "Choose materials directory") do
      {:ok, path} ->
        {:noreply, assign(socket, materials_dir_draft: Path.expand(path))}

      :cancelled ->
        {:noreply, socket}

      {:error, reason} ->
        {:noreply, dialog_error(socket, reason)}
    end
  end

  def handle_event("set_materials_dir", %{"path" => path}, socket) do
    path = String.trim(path)

    if path == "" do
      {:noreply, socket}
    else
      {:noreply, assign(socket, materials_dir_draft: Path.expand(path))}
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

  # --- SEC EDGAR -----------------------------------------------------------

  def handle_event("save_edgar_draft", %{"edgar_email" => email} = params, socket) do
    email = String.trim(email)
    ua = if email == "", do: Map.get(params, "edgar_user_agent", ""), else: "Equuleus (#{email})"

    scraper =
      case Map.get(params, "scraper_user_agent") do
        nil -> ua
        "" -> ua
        custom -> String.trim(custom)
      end

    {:noreply,
     assign(socket,
       edgar_email: email,
       edgar_user_agent: String.trim(ua),
       scraper_user_agent: scraper
     )}
  end

  # --- AI providers (draft until Finish) -----------------------------------

  def handle_event("save_provider", %{"backend" => backend, "field" => field_params}, socket) do
    case LLM.backend_module(backend) do
      {:ok, module} ->
        values =
          Enum.reduce(module.config_spec(), %{}, fn field, acc ->
            key = to_string(field.key)
            incoming = Map.get(field_params, key)

            value =
              cond do
                field.type == :secret and incoming in [nil, ""] ->
                  # Keep previous draft / presence; empty secret means "unchanged".
                  get_in(socket.assigns.provider_drafts, [backend, key]) ||
                    secret_presence_token(module, field.key)

                true ->
                  String.trim(incoming || "")
              end

            Map.put(acc, key, value)
          end)

        # Merge into existing drafts so untouched keys (secrets) are preserved.
        previous = Map.get(socket.assigns.provider_drafts, backend, %{})
        merged = Map.merge(previous, values)

        drafts = Map.put(socket.assigns.provider_drafts, backend, merged)

        {:noreply,
         socket
         |> assign(provider_drafts: drafts)
         |> put_flash(:info, "Saved #{backend} for finish.")}

      {:error, :unknown_backend} ->
        {:noreply, put_flash(socket, :error, "Unknown backend: #{backend}")}
    end
  end

  def handle_event("test_connection", %{"backend" => backend}, socket) do
    # Persist this backend's draft first so test_connection sees it via Settings/Config.
    socket = persist_provider_draft!(socket, backend)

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
      {:noreply, assign(socket, active_chat_backend: backend)}
    else
      {:noreply, put_flash(socket, :error, "Unknown backend: #{backend}")}
    end
  end

  def handle_event("set_embed_backend", %{"backend" => backend}, socket) do
    if backend in socket.assigns.embed_capable_backends do
      {:noreply, assign(socket, embed_backend: backend)}
    else
      {:noreply, put_flash(socket, :error, "#{backend} doesn't support embeddings.")}
    end
  end

  # --- Finish --------------------------------------------------------------

  def handle_event("toggle_show_welcome", params, socket) do
    enabled? = Map.get(params, "show") in ["true", "on", "1"]
    {:noreply, assign(socket, show_welcome_on_startup: enabled?)}
  end

  def handle_event("finish", _params, socket) do
    socket
    |> commit_all_drafts!()
    |> then(fn socket ->
      Settings.put("onboarding_completed", true)
      Settings.put("show_welcome_on_startup", socket.assigns.show_welcome_on_startup)

      {:noreply,
       socket
       |> put_flash(:info, "You're set up. Welcome to Equuleus.")
       |> push_navigate(to: ~p"/")}
    end)
  end

  # --- PubSub / PathPicker -------------------------------------------------

  @impl true
  def handle_info({:path_selected, "create-database-picker", path}, socket) do
    do_create_database(path, socket)
  end

  def handle_info({:path_selected, "open-database-picker", path}, socket) do
    do_open_database(path, socket)
  end

  def handle_info({:path_selected, "materials-dir-picker", path}, socket) do
    {:noreply, assign(socket, materials_dir_draft: Path.expand(String.trim(path)))}
  end

  def handle_info({:database_switched, path}, socket) do
    # After opening an existing DB, re-seed drafts from that DB's settings.
    {:noreply,
     socket
     |> assign(current_database_path: path)
     |> assign_edgar_draft()
     |> assign_backend_drafts()
     |> assign(materials_dir_draft: Materials.materials_dir())}
  end

  # --- Commit helpers ------------------------------------------------------

  defp commit_all_drafts!(socket) do
    Enum.each(socket.assigns.providers, fn provider ->
      persist_provider_fields!(provider.module, provider.name, socket.assigns.provider_drafts)
    end)

    Settings.put(Config.settings_key(LLM, :default_backend), socket.assigns.active_chat_backend)
    Settings.put(Config.settings_key(LLM, :embed_backend), socket.assigns.embed_backend)

    if socket.assigns.edgar_user_agent not in [nil, ""] do
      Settings.put(
        Config.settings_key(Equuleus.Edgar, :user_agent),
        String.trim(socket.assigns.edgar_user_agent)
      )
    end

    if socket.assigns.scraper_user_agent not in [nil, ""] do
      Settings.put(
        Config.settings_key(Equuleus.Scraper, :user_agent),
        String.trim(socket.assigns.scraper_user_agent)
      )
    end

    Materials.put_materials_dir(socket.assigns.materials_dir_draft)
    socket
  end

  defp persist_provider_draft!(socket, backend) do
    case LLM.backend_module(backend) do
      {:ok, module} ->
        persist_provider_fields!(module, backend, socket.assigns.provider_drafts)
        socket

      _ ->
        socket
    end
  end

  defp persist_provider_fields!(module, backend, drafts) do
    values = Map.get(drafts, backend, %{})

    Enum.each(module.config_spec(), fn field ->
      key = to_string(field.key)
      value = Map.get(values, key)

      cond do
        field.type == :secret and value in [nil, "", :__secret_present__] ->
          :ok

        field.type == :secret ->
          Settings.put_secret(Config.settings_key(module, field.key), String.trim(value))

        value in [nil, ""] ->
          :ok

        true ->
          Settings.put(Config.settings_key(module, field.key), String.trim(value))
      end
    end)
  end

  defp secret_presence_token(module, key) do
    if is_nil(Config.get(module, key)), do: "", else: :__secret_present__
  end

  defp do_create_database(path, socket) do
    case Database.create_new(path) do
      :ok ->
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
        put_flash(socket, :info, "Switched to #{Path.basename(path)}.")

      {:error, {:restart_failed, _reason}} ->
        put_flash(socket, :error, restart_failed_message(path))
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

  defp next_step(step) do
    idx = Enum.find_index(@steps, &(&1 == step))
    Enum.at(@steps, min(idx + 1, length(@steps) - 1))
  end

  defp prev_step(step) do
    idx = Enum.find_index(@steps, &(&1 == step))
    Enum.at(@steps, max(idx - 1, 0))
  end

  defp step_index(step), do: Enum.find_index(@steps, &(&1 == step)) + 1

  defp step_label(:welcome), do: "Welcome"
  defp step_label(:data), do: "Data"
  defp step_label(:edgar), do: "SEC EDGAR"
  defp step_label(:ai), do: "AI"
  defp step_label(:finish), do: "Finish"

  defp summary_lines(assigns) do
    [
      {"Database", assigns.current_database_path},
      {"Materials", assigns.materials_dir_draft},
      {"SEC user agent", blank_as_skipped(assigns.edgar_user_agent)},
      {"Chat backend", assigns.active_chat_backend},
      {"Embedding backend", assigns.embed_backend}
    ]
  end

  defp blank_as_skipped(value) when value in [nil, ""], do: "(skipped — set later in Settings)"
  defp blank_as_skipped(value), do: value

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.onboarding flash={@flash}>
      <div id="onboarding-wizard" class="space-y-6">
        <div class="flex flex-wrap items-center gap-2 text-sm text-base-content/60">
          <span
            :for={s <- @steps}
            class={[
              "badge badge-sm",
              s == @step && "badge-primary",
              step_index(s) < step_index(@step) && "badge-ghost"
            ]}
          >
            {step_index(s)}. {step_label(s)}
          </span>
        </div>

        <.welcome_step :if={@step == :welcome} />
        <.data_step
          :if={@step == :data}
          desktop?={@desktop?}
          current_database_path={@current_database_path}
          materials_dir_draft={@materials_dir_draft}
        />
        <.edgar_step
          :if={@step == :edgar}
          edgar_email={@edgar_email}
          edgar_user_agent={@edgar_user_agent}
          scraper_user_agent={@scraper_user_agent}
        />
        <.ai_step
          :if={@step == :ai}
          providers={@providers}
          provider_drafts={@provider_drafts}
          test_results={@test_results}
          active_chat_backend={@active_chat_backend}
          embed_backend={@embed_backend}
          embed_capable_backends={@embed_capable_backends}
          ollama_status={@ollama_status}
          pdftotext_available?={@pdftotext_available?}
          pdftotext_hint={@pdftotext_hint}
        />
        <.finish_step
          :if={@step == :finish}
          summary={summary_lines(assigns)}
          show_welcome_on_startup={@show_welcome_on_startup}
        />

        <div class="flex flex-wrap items-center justify-between gap-2 pt-2 border-t border-base-200">
          <button
            :if={@step != :welcome}
            id="onboarding-back"
            type="button"
            class="btn btn-sm btn-ghost"
            phx-click="prev_step"
          >
            Back
          </button>
          <span :if={@step == :welcome}></span>

          <div class="flex gap-2">
            <button
              :if={@step not in [:welcome, :finish]}
              id="onboarding-skip"
              type="button"
              class="btn btn-sm btn-ghost"
              phx-click="skip_step"
            >
              Skip
            </button>
            <button
              :if={@step != :finish}
              id="onboarding-next"
              type="button"
              class="btn btn-sm btn-primary"
              phx-click="next_step"
            >
              Next
            </button>
            <.button
              :if={@step == :finish}
              id="onboarding-finish"
              phx-click="finish"
              variant="primary"
            >
              Finish
            </.button>
          </div>
        </div>
      </div>

      <dialog id="db-migration-modal" class="modal" open={!!@pending_db_migration}>
        <div class="modal-box">
          <h3 class="text-lg font-semibold">Upgrade required</h3>
          <p :if={@pending_db_migration} class="py-2 text-sm">
            This database has <span class="font-semibold">{@pending_db_migration.count}</span>
            pending migration(s) and will be upgraded to the current schema. A backup copy will be
            made next to it first.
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
    </Layouts.onboarding>
    """
  end

  defp welcome_step(assigns) do
    ~H"""
    <section id="onboarding-step-welcome" class="space-y-4">
      <h1 class="text-3xl font-semibold tracking-tight">Welcome to Equuleus</h1>
      <p class="text-base-content/80">
        Equuleus is a local financial-research assistant. It tracks companies via SEC EDGAR,
        builds a private knowledge base from filings and your own reading materials, and answers
        questions through an AI chat agent you configure.
      </p>
      <p class="rounded-box border border-base-200 bg-base-100 p-4 text-sm">
        <span class="font-semibold">Local-first:</span>
        your data stays on this machine. The only network calls are to the AI provider you choose
        (and SEC EDGAR when you sync company data).
      </p>
      <p class="text-sm text-base-content/60">
        This short setup walks through storage location, SEC contact info, and AI providers.
        Every step is skippable — you can change anything later in Settings.
      </p>
    </section>
    """
  end

  attr :desktop?, :boolean, required: true
  attr :current_database_path, :string, required: true
  attr :materials_dir_draft, :string, required: true

  defp data_step(assigns) do
    ~H"""
    <section id="onboarding-step-data" class="space-y-4">
      <h1 class="text-2xl font-semibold tracking-tight">Where your data lives</h1>
      <p class="text-sm text-base-content/70">
        Equuleus stores everything in a SQLite database and a materials folder on this computer.
        Returning users can open an existing database to pick up where they left off.
      </p>

      <div class="rounded-box border border-base-200 bg-base-100 p-4 space-y-3">
        <h2 class="font-semibold">Database</h2>
        <p class="text-sm">
          <span class="text-base-content/60">Current:</span>
          <code id="onboarding-db-path" class="ml-1 break-all">{@current_database_path}</code>
        </p>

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

      <div class="rounded-box border border-base-200 bg-base-100 p-4 space-y-3">
        <h2 class="font-semibold">Materials directory</h2>
        <p class="text-sm">
          <span class="text-base-content/60">Will use:</span>
          <code id="onboarding-materials-dir" class="ml-1 break-all">{@materials_dir_draft}</code>
        </p>

        <button
          :if={@desktop?}
          id="choose-materials-dir"
          type="button"
          class="btn btn-sm"
          phx-click="choose_materials_dir"
        >
          Choose directory…
        </button>

        <.live_component
          :if={!@desktop?}
          module={PathPicker}
          id="materials-dir-picker"
          label="Materials directory"
          value={@materials_dir_draft}
          placeholder={@materials_dir_draft}
          button_label="Use this path"
        />
      </div>
    </section>
    """
  end

  attr :edgar_email, :string, required: true
  attr :edgar_user_agent, :string, required: true
  attr :scraper_user_agent, :string, required: true

  defp edgar_step(assigns) do
    ~H"""
    <section id="onboarding-step-edgar" class="space-y-4">
      <h1 class="text-2xl font-semibold tracking-tight">SEC EDGAR contact</h1>
      <p class="text-sm text-base-content/70">
        The SEC asks every automated client to identify itself with a descriptive user agent
        (app name + a real email) so they can reach you if traffic needs throttling.
      </p>

      <form
        id="edgar-draft-form"
        phx-change="save_edgar_draft"
        phx-submit="save_edgar_draft"
        class="rounded-box border border-base-200 bg-base-100 p-4 space-y-3"
      >
        <label class="fieldset block">
          <span class="label mb-1">Contact email</span>
          <input
            type="email"
            id="edgar-email"
            name="edgar_email"
            value={@edgar_email}
            placeholder="you@example.com"
            class="w-full input"
          />
        </label>
        <p :if={@edgar_user_agent not in [nil, ""]} class="text-sm">
          <span class="text-base-content/60">User agent:</span>
          <code id="edgar-ua-preview" class="ml-1">{@edgar_user_agent}</code>
        </p>
        <input type="hidden" name="edgar_user_agent" value={@edgar_user_agent} />
        <input type="hidden" name="scraper_user_agent" value={@scraper_user_agent} />
      </form>
    </section>
    """
  end

  attr :providers, :list, required: true
  attr :provider_drafts, :map, required: true
  attr :test_results, :map, required: true
  attr :active_chat_backend, :string, required: true
  attr :embed_backend, :string, required: true
  attr :embed_capable_backends, :list, required: true
  attr :ollama_status, :any, required: true
  attr :pdftotext_available?, :boolean, required: true
  attr :pdftotext_hint, :string, required: true

  defp ai_step(assigns) do
    ~H"""
    <section id="onboarding-step-ai" class="space-y-4">
      <h1 class="text-2xl font-semibold tracking-tight">AI provider</h1>
      <p class="text-sm text-base-content/70">
        Pick at least one chat provider and an embedding provider. Settings are kept as drafts
        until you finish — Test connection applies the draft first so the check is accurate.
      </p>

      <div class="rounded-box border border-base-200 bg-base-100 p-4 text-sm space-y-2">
        <p>
          <span class="font-semibold">Ollama (local):</span>
          <%= case @ollama_status do %>
            <% {:ok, models} -> %>
              <span id="ollama-status" class="text-success">
                reachable ({length(models)} model(s) available)
              </span>
            <% {:error, _} -> %>
              <span id="ollama-status" class="text-warning">
                not reachable — install from
                <a href="https://ollama.com" target="_blank" rel="noreferrer" class="link">ollama.com</a>
                then <code>ollama pull</code>
                a chat and embedding model.
              </span>
          <% end %>
        </p>
        <p>
          <span class="font-semibold">PDF extraction (pdftotext):</span>
          <%= if @pdftotext_available? do %>
            <span id="pdftotext-status" class="text-success">installed</span>
          <% else %>
            <span id="pdftotext-status" class="text-warning">not found</span> — {@pdftotext_hint}
          <% end %>
        </p>
      </div>

      <div class="grid gap-4 sm:grid-cols-2">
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
          field_values={Map.get(@provider_drafts, provider.name)}
        />
      </div>
    </section>
    """
  end

  attr :summary, :list, required: true
  attr :show_welcome_on_startup, :boolean, required: true

  defp finish_step(assigns) do
    ~H"""
    <section id="onboarding-step-finish" class="space-y-4">
      <h1 class="text-2xl font-semibold tracking-tight">You're ready</h1>
      <p class="text-sm text-base-content/70">
        Review what's configured. Anything skipped can be filled in later under Settings.
      </p>

      <dl id="onboarding-summary" class="rounded-box border border-base-200 bg-base-100 p-4 space-y-2">
        <div :for={{label, value} <- @summary} class="text-sm">
          <dt class="font-semibold text-base-content/70">{label}</dt>
          <dd class="break-all">{value}</dd>
        </div>
      </dl>

      <form id="show-welcome-finish-form" phx-change="toggle_show_welcome">
        <label class="flex items-center gap-2 cursor-pointer">
          <input
            type="checkbox"
            id="show-welcome-on-startup"
            name="show"
            value="true"
            checked={@show_welcome_on_startup}
            class="checkbox checkbox-sm"
          />
          <span class="text-sm">Show this screen on startup</span>
        </label>
      </form>
    </section>
    """
  end
end
