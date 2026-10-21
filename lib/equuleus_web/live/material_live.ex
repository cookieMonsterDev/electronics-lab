defmodule EquuleusWeb.MaterialLive do
  use EquuleusWeb, :live_view

  alias Equuleus.Materials
  alias Equuleus.Materials.Labels
  alias Equuleus.RAG

  @preview_chars 1000

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Materials.get_material(id) do
      nil ->
        {:ok,
         socket
         |> put_flash(:error, "That material could not be found.")
         |> push_navigate(to: ~p"/materials")}

      material ->
        if connected?(socket), do: Materials.subscribe_to_sync(material.id)
        {:ok, socket |> assign(reprocess_queued?: false) |> assign_material_data(material)}
    end
  end

  @impl true
  def handle_event("reprocess", _params, socket) do
    case Materials.enqueue_ingest(socket.assigns.material) do
      {:error, reason} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "Couldn't queue re-processing: #{EquuleusWeb.LLMErrorMessage.format(reason)}"
         )}

      {:ok, _material} ->
        {:noreply, socket |> assign(reprocess_queued?: true) |> refresh()}
    end
  end

  def handle_event("delete", _params, socket) do
    case Materials.delete_material(socket.assigns.material) do
      {:ok, _} ->
        {:noreply, push_navigate(socket, to: ~p"/materials")}

      {:error, reason} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "Couldn't delete material: #{EquuleusWeb.LLMErrorMessage.format(reason)}"
         )}
    end
  end

  @impl true
  def handle_info(
        {:material_ingest, id, message},
        %{assigns: %{material: %{id: id}}} = socket
      ) do
    {:noreply, socket |> assign(reprocess_queued?: false) |> apply_ingest_message(message)}
  end

  def handle_info({:material_ingest, _other_id, _message}, socket), do: {:noreply, socket}

  def handle_info(_msg, socket), do: {:noreply, socket}

  defp apply_ingest_message(socket, :done) do
    socket
    |> refresh()
    |> put_flash(:info, "Processing complete.")
  end

  defp apply_ingest_message(socket, {:error, _reason}) do
    socket
    |> refresh()
    |> put_flash(:error, "Processing failed. See the error below.")
  end

  defp refresh(socket) do
    case Materials.get_material(socket.assigns.material.id) do
      # Deleted (e.g. from another tab) between the ingest finishing and
      # this progress message arriving — keep showing the last known state
      # rather than crash on a now-missing row.
      nil -> socket
      material -> assign_material_data(socket, material)
    end
  end

  defp assign_material_data(socket, material) do
    # Load chunks for preview only — do not keep the full document in assigns.
    document = RAG.material_document(material.id)

    assign(socket,
      page_title: material.title,
      material: material,
      chunk_count: if(document, do: length(document.chunks), else: 0),
      preview: preview_text(document)
    )
  end

  defp preview_text(nil), do: nil

  defp preview_text(document) do
    document.chunks
    |> Enum.sort_by(& &1.position)
    |> Enum.map_join(" ", & &1.text)
    |> String.slice(0, @preview_chars)
  end

  defp preview_chars, do: @preview_chars

  defp processing?(material), do: material.status == :processing

  defp busy?(material, queued?), do: queued? or processing?(material)

  defp reprocess_label(material, queued?) do
    cond do
      processing?(material) -> "Processing…"
      queued? -> "Queued…"
      true -> "Update data"
    end
  end

  defp material_status_tone(status), do: Labels.status_tone(status)
  defp kind_label(kind), do: Labels.kind_label(kind)

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} active_tab={:materials}>
      <.header>
        {@material.title}
        <:subtitle>
          {kind_label(@material.kind)}
          <span :if={@material.author}>· {@material.author}</span>
        </:subtitle>
        <:actions>
          <.link navigate={~p"/materials"} class="btn btn-ghost btn-sm">
            <.icon name="hero-arrow-left" class="size-4" /> Back
          </.link>
          <.button
            id="reprocess-button"
            phx-click="reprocess"
            phx-disable-with="Queueing…"
            disabled={busy?(@material, @reprocess_queued?)}
          >
            <.icon
              name="hero-arrow-path"
              class={["size-4", busy?(@material, @reprocess_queued?) && "animate-spin"]}
            />
            {reprocess_label(@material, @reprocess_queued?)}
          </.button>
          <button
            id="delete-material-button"
            class="btn btn-ghost btn-sm text-error"
            phx-click="delete"
            data-confirm={"Permanently delete #{@material.title}? This removes its ingested data."}
          >
            Delete
          </button>
        </:actions>
      </.header>

      <div id="material-status" class="mb-5 space-y-1.5">
        <.status_badge tone={material_status_tone(@material.status)}>
          {@material.status}
        </.status_badge>
        <p :if={@material.status == :error} class="text-sm text-error">
          Processing failed: {@material.processing_error}
        </p>
        <.loading_indicator
          :if={processing?(@material)}
          id="material-processing"
          label="Processing…"
        />
      </div>

      <div class="space-y-0">
        <.panel id="metadata" variant={:quiet} class="pt-1">
          <h2 class="mb-3 text-sm font-semibold uppercase tracking-wide text-base-content/55">
            Metadata
          </h2>
          <.list>
            <:item title="Kind">{kind_label(@material.kind)}</:item>
            <:item title="Author">{@material.author}</:item>
            <:item title="Source URL">
              <a
                :if={@material.source_url}
                href={@material.source_url}
                target="_blank"
                rel="noopener noreferrer"
                class="link"
              >
                {@material.source_url}
              </a>
            </:item>
            <:item title="Added">{format_timestamp(@material.inserted_at)}</:item>
          </.list>
        </.panel>

        <.panel id="knowledge-base" variant={:quiet} class="pt-6">
          <div class="mb-3 flex items-center justify-between gap-3">
            <h2 class="text-sm font-semibold uppercase tracking-wide text-base-content/55">
              Knowledge base
            </h2>
            <span id="chunk-count" class="text-sm text-base-content/65">{@chunk_count} chunks</span>
          </div>
          <div :if={is_nil(@preview)} class="text-sm text-base-content/65">
            Not yet ingested — processing hasn't completed.
          </div>
          <p :if={@preview} id="text-preview" class="whitespace-pre-line text-sm text-base-content/80">
            {@preview}{if String.length(@preview) >= preview_chars(), do: "…"}
          </p>
        </.panel>
      </div>
    </Layouts.app>
    """
  end
end
