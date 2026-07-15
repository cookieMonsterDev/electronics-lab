defmodule EquuleusWeb.MaterialsLive do
  use EquuleusWeb, :live_view

  alias Equuleus.Materials
  alias Equuleus.Workers.MaterialIngest

  @accepted_extensions ~w(.pdf .epub .txt .md)

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(
       page_title: "Materials",
       show_add_modal: false,
       add_mode: :upload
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
    file_paths =
      consume_uploaded_entries(socket, :material_file, fn %{path: tmp_path}, entry ->
        # Relative to `Materials.materials_dir/0`; absolute path via
        # `Materials.absolute_path/1`.
        relative = "#{System.unique_integer([:positive])}-#{entry.client_name}"
        dest = Path.join(Materials.materials_dir(), relative)

        File.cp!(tmp_path, dest)
        {:ok, relative}
      end)

    case file_paths do
      [file_path] ->
        create_and_enqueue(socket, %{
          title: presence(title) || Path.basename(file_path),
          author: presence(author),
          kind: kind,
          file_path: file_path
        })

      [] ->
        {:noreply, put_flash(socket, :error, "Choose a file to upload.")}
    end
  end

  def handle_event(
        "save_url",
        %{"title" => title, "author" => author, "source_url" => url},
        socket
      ) do
    create_and_enqueue(socket, %{
      title: presence(title) || url,
      author: presence(author),
      kind: :url,
      source_url: url
    })
  end

  def handle_event("delete", %{"id" => id}, socket) do
    case Materials.get_material(id) do
      nil ->
        {:noreply, put_flash(socket, :error, "That material no longer exists.")}

      material ->
        {:ok, _} = Materials.delete_material(material)

        {:noreply,
         socket
         |> assign(materials_count: socket.assigns.materials_count - 1)
         |> stream_delete(:materials, material)}
    end
  end

  defp create_and_enqueue(socket, attrs) do
    case Materials.create_material(attrs) do
      {:ok, material} ->
        {:ok, _job} = Oban.insert(MaterialIngest.new(%{"material_id" => material.id}))

        {:noreply,
         socket
         |> assign(show_add_modal: false, materials_count: socket.assigns.materials_count + 1)
         |> stream_insert(:materials, material, at: 0)
         |> put_flash(:info, "Added #{material.title}.")}

      {:error, changeset} ->
        {:noreply,
         put_flash(socket, :error, "Couldn't add material: #{error_summary(changeset)}")}
    end
  end

  defp presence(nil), do: nil
  defp presence(""), do: nil
  defp presence(value), do: String.trim(value)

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

  defp parse_sort_dir("asc"), do: :asc
  defp parse_sort_dir(_other), do: :desc

  defp error_summary(changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {msg, opts} ->
      Enum.reduce(opts, msg, fn {key, value}, acc ->
        String.replace(acc, "%{#{key}}", to_string(value))
      end)
    end)
    |> Enum.map_join(", ", fn {field, msgs} -> "#{field} #{Enum.join(msgs, ", ")}" end)
  end

  defp sort_indicator(assigns_sort_by, assigns_sort_dir, field) do
    cond do
      assigns_sort_by != field -> ""
      assigns_sort_dir == :asc -> "▲"
      true -> "▼"
    end
  end

  defp material_status_tone(:pending), do: :ghost
  defp material_status_tone(:processing), do: :info
  defp material_status_tone(:ready), do: :success
  defp material_status_tone(:error), do: :error
  defp material_status_tone(_), do: :ghost

  defp kind_label(:book), do: "Book"
  defp kind_label(:article), do: "Article"
  defp kind_label(:note), do: "Note"
  defp kind_label(:url), do: "URL"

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

      <div class="flex flex-wrap items-center gap-3 mb-4">
        <input
          id="material-search"
          type="text"
          value={@search}
          placeholder="Search by title or author…"
          class="input input-bordered input-sm w-full max-w-xs"
          phx-keyup="search"
          phx-debounce="300"
        />
        <div class="join">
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

      <table :if={@materials_count > 0} class="table table-zebra">
        <thead>
          <tr>
            <th :for={
              {field, label} <- [
                {"title", "Title"},
                {"kind", "Kind"},
                {"author", "Author"},
                {"status", "Status"},
                {"inserted_at", "Added"}
              ]
            }>
              <button
                class="inline-flex items-center gap-1 font-semibold cursor-pointer"
                phx-click="toggle_sort"
                phx-value-field={field}
              >
                {label}
                <span class="text-xs">{sort_indicator(
                  @sort_by,
                  @sort_dir,
                  String.to_existing_atom(field)
                )}</span>
              </button>
            </th>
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
            <td>{Calendar.strftime(material.inserted_at, "%Y-%m-%d %H:%M")}</td>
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

      <dialog id="add-material-modal" class="modal" open={@show_add_modal}>
        <div class="modal-box">
          <h3 class="text-lg font-semibold">Add material</h3>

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
                <span class="truncate">{entry.client_name}</span>
                <button
                  type="button"
                  class="text-error"
                  phx-click="cancel_upload"
                  phx-value-ref={entry.ref}
                  aria-label="Cancel"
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
              <.button id="submit-add-material-upload">Add</.button>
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
              <.button id="submit-add-material-url">Add</.button>
            </div>
          </form>
        </div>
        <button class="modal-backdrop" phx-click="close_add_modal" aria-label="Close"></button>
      </dialog>
    </Layouts.app>
    """
  end
end
