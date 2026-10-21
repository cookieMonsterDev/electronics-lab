defmodule EquuleusWeb.MaterialsLive do
  use EquuleusWeb, :live_view

  alias Equuleus.Materials
  alias Equuleus.Materials.Labels
  alias EquuleusWeb.LiveHelpers

  @accepted_extensions ~w(.pdf .epub .txt .md)

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(
       page_title: "Materials",
       show_add_modal: false,
       add_mode: :upload,
       subscribed_material_ids: MapSet.new()
     )
     |> allow_upload(:material_file,
       accept: @accepted_extensions,
       max_entries: 1,
       max_file_size: 20_000_000
     )}
  end

  @impl true
  def handle_params(params, _url, socket) do
    search = params["search"] || ""
    sort_by = parse_sort_by(params["sort_by"])
    sort_dir = parse_sort_dir(params["sort_dir"])
    status = params["status"]

    materials =
      Materials.list_materials(
        search: search,
        sort_by: sort_by,
        sort_dir: sort_dir,
        status: status
      )

    {:noreply,
     socket
     |> LiveHelpers.sync_row_subscriptions(
       :subscribed_material_ids,
       MapSet.new(materials, & &1.id),
       &Materials.subscribe_to_sync/1,
       &Materials.unsubscribe_from_sync/1
     )
     |> assign(
       search: search,
       sort_by: sort_by,
       sort_dir: sort_dir,
       status: status,
       materials_count: length(materials)
     )
     |> stream(:materials, materials, reset: true)}
  end

  @impl true
  def handle_event("search", %{"value" => term}, socket) do
    {:noreply, push_patch(socket, to: build_path(socket, search: term))}
  end

  def handle_event("toggle_sort", %{"field" => field}, socket) do
    new_sort_by = parse_sort_by(field)

    new_sort_dir =
      if new_sort_by == socket.assigns.sort_by and socket.assigns.sort_dir == :asc,
        do: :desc,
        else: :asc

    {:noreply, push_patch(socket, to: build_path(socket, sort_by: field, sort_dir: new_sort_dir))}
  end

  def handle_event("filter_status", %{"status" => status}, socket) do
    {:noreply, push_patch(socket, to: build_path(socket, status: status))}
  end

  def handle_event("open_add_modal", _params, socket) do
    {:noreply, assign(socket, show_add_modal: true, add_mode: :upload)}
  end

  def handle_event("close_add_modal", _params, socket) do
    {:noreply, assign(socket, show_add_modal: false)}
  end

  def handle_event("set_add_mode", %{"mode" => mode}, socket) do
    # `mode` is attacker-controlled as far as the server is concerned (a
    # tampered `phx-value-mode`) — whitelist instead of
    # `String.to_existing_atom/1`, which would crash the LiveView on any
    # value that isn't already a known atom.
    case mode do
      "upload" -> {:noreply, assign(socket, add_mode: :upload)}
      "url" -> {:noreply, assign(socket, add_mode: :url)}
      _ -> {:noreply, socket}
    end
  end

  def handle_event("validate", _params, socket), do: {:noreply, socket}

  def handle_event("cancel_upload", %{"ref" => ref}, socket) do
    {:noreply, cancel_upload(socket, :material_file, ref)}
  end

  def handle_event(
        "save_upload",
        %{"title" => title, "author" => author, "kind" => kind},
        socket
      ) do
    results =
      consume_uploaded_entries(socket, :material_file, fn %{path: tmp_path}, entry ->
        # Create the DB row *before* copying so a failed insert never leaves
        # an orphaned file. Relative to `Materials.materials_dir/0`; absolute
        # path via `Materials.absolute_path/1`.
        relative = "#{System.unique_integer([:positive])}-#{entry.client_name}"
        dest = Path.join(Materials.materials_dir(), relative)

        attrs = %{
          title: presence(title) || Path.basename(relative),
          author: presence(author),
          kind: kind,
          file_path: relative
        }

        case Materials.create_material(attrs) do
          {:ok, material} ->
            try do
              File.cp!(tmp_path, dest)
              {:ok, {:created, material}}
            rescue
              e ->
                # Copy failed after insert — drop the row and any partial dest.
                _ = Materials.delete_material(material)
                _ = File.rm(dest)
                reraise e, __STACKTRACE__
            end

          {:error, changeset} ->
            {:ok, {:invalid, changeset}}
        end
      end)

    case results do
      [{:created, material}] ->
        finish_enqueue(socket, material)

      [{:invalid, changeset}] ->
        {:noreply,
         put_flash(socket, :error, "Couldn't add material: #{error_summary(changeset)}")}

      [] ->
        {:noreply, put_flash(socket, :error, "Choose a file to upload.")}
    end
  end

  def handle_event(
        "save_url",
        %{"title" => title, "author" => author, "source_url" => url},
        socket
      ) do
    case Materials.create_material(%{
           title: presence(title) || url,
           author: presence(author),
           kind: :url,
           source_url: url
         }) do
      {:ok, material} ->
        finish_enqueue(socket, material)

      {:error, changeset} ->
        {:noreply,
         put_flash(socket, :error, "Couldn't add material: #{error_summary(changeset)}")}
    end
  end

  def handle_event("delete", %{"id" => id}, socket) do
    case Materials.get_material(id) do
      nil ->
        {:noreply, put_flash(socket, :error, "That material no longer exists.")}

      material ->
        case Materials.delete_material(material) do
          {:ok, _} ->
            {:noreply,
             socket
             |> assign(materials_count: socket.assigns.materials_count - 1)
             |> stream_delete(:materials, material)}

          {:error, _reason} ->
            {:noreply, put_flash(socket, :error, "Couldn't delete #{material.title}.")}
        end
    end
  end

  @impl true
  def handle_info({:material_ingest, material_id, _message}, socket) do
    {:noreply,
     LiveHelpers.refresh_subscribed_row(
       socket,
       :subscribed_material_ids,
       material_id,
       &Materials.get_material/1,
       &refresh_row/2
     )}
  end

  def handle_info(_msg, socket), do: {:noreply, socket}

  # Ingest moves a material between statuses, so under a status filter the
  # row may no longer belong in the list.
  defp refresh_row(socket, material) do
    LiveHelpers.refresh_stream_row(socket, material,
      stream: :materials,
      count_key: :materials_count,
      ids_key: :subscribed_material_ids,
      visible?: visible?(socket, material),
      unsubscribe: &Materials.unsubscribe_from_sync/1
    )
  end

  # In-memory mirror of `Materials.list_materials/1`'s status and search
  # filters (SQLite's LIKE only folds ASCII case).
  defp visible?(socket, material) do
    %{status: status, search: search} = socket.assigns

    status_match? = status in [nil, ""] or to_string(material.status) == status

    search_match? =
      search == "" or
        Enum.any?([material.title, material.author], fn value ->
          is_binary(value) and
            String.contains?(String.downcase(value, :ascii), String.downcase(search, :ascii))
        end)

    status_match? and search_match?
  end

  defp finish_enqueue(socket, material) do
    {material, flash_kind, flash_message} =
      case Materials.enqueue_ingest(material) do
        {:error, _reason} ->
          {material, :error,
           "Added #{material.title}, but couldn't start ingestion. Try again from the material page."}

        {:ok, material} ->
          {material, :info, "Added #{material.title}."}
      end

    socket =
      socket
      |> assign(show_add_modal: false)
      |> put_flash(flash_kind, flash_message)

    if visible?(socket, material) do
      if connected?(socket), do: Materials.subscribe_to_sync(material.id)

      {:noreply,
       socket
       |> assign(
         materials_count: socket.assigns.materials_count + 1,
         subscribed_material_ids: MapSet.put(socket.assigns.subscribed_material_ids, material.id)
       )
       |> stream_insert(:materials, material, at: 0)}
    else
      {:noreply, socket}
    end
  end

  defp build_path(socket, overrides) do
    params =
      %{
        search: socket.assigns.search,
        sort_by: socket.assigns.sort_by,
        sort_dir: socket.assigns.sort_dir,
        status: socket.assigns.status
      }
      |> Map.merge(Map.new(overrides))
      |> Enum.reject(fn {_k, v} -> v in [nil, ""] end)

    ~p"/materials?#{params}"
  end

  defp parse_sort_by("author"), do: :author
  defp parse_sort_by("kind"), do: :kind
  defp parse_sort_by("status"), do: :status
  defp parse_sort_by("inserted_at"), do: :inserted_at
  defp parse_sort_by(_other), do: :title

  defp parse_sort_dir(value), do: LiveHelpers.parse_sort_dir(value, :desc)

  defp kind_label(kind), do: Labels.kind_label(kind)
  defp material_status_tone(status), do: Labels.status_tone(status)

  # Submitting before every entry finished uploading (or while one is
  # rejected) would consume nothing and silently drop the file.
  defp upload_pending?(upload) do
    upload.errors != [] or
      Enum.any?(upload.entries, fn entry ->
        not entry.done? or upload_errors(upload, entry) != []
      end)
  end

  defp upload_error_messages(upload) do
    general = Enum.map(upload.errors, &error_to_string/1)

    per_entry =
      Enum.flat_map(upload.entries, fn entry ->
        Enum.map(upload_errors(upload, entry), &error_to_string/1)
      end)

    general ++ per_entry
  end

  defp error_to_string(:too_large), do: "File is too large (max 20MB)."
  defp error_to_string(:not_accepted), do: "Unsupported file type."
  defp error_to_string(:too_many_files), do: "Only one file at a time."
  defp error_to_string(other), do: to_string(other)

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} active_tab={:materials}>
      <.header>
        Materials
        <:subtitle>Upload books, articles, and notes for learning-oriented retrieval.</:subtitle>
        <:actions>
          <.button id="add-material-button" variant="primary" phx-click="open_add_modal">
            <.icon name="hero-plus" class="size-4" /> Add material
          </.button>
        </:actions>
      </.header>

      <div class="mb-3 flex flex-wrap items-center gap-3">
        <input
          id="material-search"
          type="search"
          value={@search}
          placeholder="Search by title or author…"
          aria-label="Search materials"
          class="input input-bordered input-sm w-full max-w-xs"
          phx-keyup="search"
          phx-debounce="300"
        />
        <div class="join" role="group" aria-label="Filter by status">
          <button
            :for={
              {status, label} <- [
                {"", "All"},
                {"pending", "Pending"},
                {"processing", "Processing"},
                {"ready", "Ready"},
                {"error", "Error"}
              ]
            }
            id={"filter-status-#{if status == "", do: "all", else: status}"}
            class={["btn btn-sm join-item", (@status || "") == status && "btn-active"]}
            phx-click="filter_status"
            phx-value-status={status}
          >
            {label}
          </button>
        </div>
      </div>

      <.empty_state :if={@materials_count == 0} id="materials-empty">
        No materials yet. Add a book, article, note, or URL to start building the knowledge base.
      </.empty_state>

      <div :if={@materials_count > 0} class="overflow-x-auto">
        <table class="table table-sm table-zebra">
          <thead>
            <tr>
              <.sortable_th
                :for={
                  {field, label} <- [
                    {:title, "Title"},
                    {:kind, "Kind"},
                    {:author, "Author"},
                    {:status, "Status"},
                    {:inserted_at, "Added"}
                  ]
                }
                field={field}
                label={label}
                sort_by={@sort_by}
                sort_dir={@sort_dir}
              />
              <th><span class="sr-only">Actions</span></th>
            </tr>
          </thead>
          <tbody id="materials" phx-update="stream">
            <tr :for={{dom_id, material} <- @streams.materials} id={dom_id}>
              <td>
                <.link navigate={~p"/materials/#{material.id}"} class="link link-hover">
                  {material.title}
                </.link>
              </td>
              <td>{kind_label(material.kind)}</td>
              <td>{material.author}</td>
              <td>
                <.status_badge tone={material_status_tone(material.status)}>
                  {material.status}
                </.status_badge>
              </td>
              <td>{format_timestamp(material.inserted_at)}</td>
              <td class="whitespace-nowrap">
                <button
                  class="btn btn-ghost btn-sm text-error"
                  phx-click="delete"
                  phx-value-id={material.id}
                  data-confirm={"Permanently delete #{material.title}? This removes its ingested data."}
                >
                  Delete
                </button>
              </td>
            </tr>
          </tbody>
        </table>
      </div>

      <.modal
        id="add-material-modal"
        open={@show_add_modal}
        on_cancel={JS.push("close_add_modal")}
      >
        <:title>Add material</:title>

        <div class="join mt-4">
          <button
            id="add-mode-upload"
            type="button"
            class={["btn btn-sm join-item", @add_mode == :upload && "btn-active"]}
            phx-click="set_add_mode"
            phx-value-mode="upload"
          >
            Upload file
          </button>
          <button
            id="add-mode-url"
            type="button"
            class={["btn btn-sm join-item", @add_mode == :url && "btn-active"]}
            phx-click="set_add_mode"
            phx-value-mode="url"
          >
            From URL
          </button>
        </div>

        <form
          :if={@add_mode == :upload}
          id="add-material-upload-form"
          phx-submit="save_upload"
          phx-change="validate"
          class="mt-4 space-y-3"
        >
          <input
            id="add-material-upload-title"
            type="text"
            name="title"
            placeholder="Title (optional — defaults to the filename)"
            class="input input-bordered w-full"
          />
          <input
            id="add-material-upload-author"
            type="text"
            name="author"
            placeholder="Author (optional)"
            class="input input-bordered w-full"
          />
          <select id="add-material-upload-kind" name="kind" class="select select-bordered w-full">
            <option value="book">Book</option>
            <option value="article">Article</option>
            <option value="note">Note</option>
          </select>

          <div
            phx-drop-target={@uploads.material_file.ref}
            class="rounded-box border border-dashed border-base-300 p-4"
          >
            <.live_file_input upload={@uploads.material_file} />
            <p class="mt-1 text-xs text-base-content/60">PDF, EPUB, TXT, or MD — up to 20MB.</p>

            <div
              :for={entry <- @uploads.material_file.entries}
              id={"upload-entry-#{entry.ref}"}
              class="mt-2 flex items-center gap-2 text-sm"
            >
              <span class="min-w-0 truncate">{entry.client_name}</span>
              <progress
                class="progress progress-primary w-24 shrink-0"
                value={entry.progress}
                max="100"
                aria-label={"Upload progress for #{entry.client_name}"}
              >
                {entry.progress}%
              </progress>
              <button
                type="button"
                class="text-error"
                phx-click="cancel_upload"
                phx-value-ref={entry.ref}
                aria-label="Remove file"
              >
                <.icon name="hero-x-mark" class="size-4" />
              </button>
            </div>

            <p
              :for={msg <- upload_error_messages(@uploads.material_file)}
              class="mt-1 text-xs text-error"
            >
              {msg}
            </p>
          </div>

          <div class="modal-action">
            <button
              id="close-add-material-modal-upload"
              type="button"
              class="btn btn-sm"
              phx-click="close_add_modal"
            >
              Cancel
            </button>
            <.button
              id="submit-add-material-upload"
              phx-disable-with="Adding…"
              disabled={upload_pending?(@uploads.material_file)}
            >
              Add
            </.button>
          </div>
        </form>

        <form
          :if={@add_mode == :url}
          id="add-material-url-form"
          phx-submit="save_url"
          class="mt-4 space-y-3"
        >
          <input
            id="add-material-url-title"
            type="text"
            name="title"
            placeholder="Title (optional — defaults to the URL)"
            class="input input-bordered w-full"
          />
          <input
            id="add-material-url-author"
            type="text"
            name="author"
            placeholder="Author (optional)"
            class="input input-bordered w-full"
          />
          <input
            id="add-material-url-source"
            type="url"
            name="source_url"
            placeholder="https://…"
            required
            class="input input-bordered w-full"
          />

          <div class="modal-action">
            <button
              id="close-add-material-modal-url"
              type="button"
              class="btn btn-sm"
              phx-click="close_add_modal"
            >
              Cancel
            </button>
            <.button id="submit-add-material-url" phx-disable-with="Adding…">Add</.button>
          </div>
        </form>
      </.modal>
    </Layouts.app>
    """
  end
end
