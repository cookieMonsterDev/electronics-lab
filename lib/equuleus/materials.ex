defmodule Equuleus.Materials do
  @moduledoc """
  Tracked learning materials (books/articles/notes/URLs): CRUD plus the
  processing lifecycle (`:pending -> :processing -> :ready | :error`) driven
  by `Equuleus.Workers.MaterialIngest`.
  """

  import Ecto.Query, warn: false

  alias Equuleus.Materials.Material
  alias Equuleus.RAG
  alias Equuleus.Repo

  @pubsub Equuleus.PubSub

  @doc """
  Lists materials, optionally filtered by `:search` (title/author
  substring) and `:status`, sorted by `:sort_by`/`:sort_dir`.
  """
  def list_materials(opts \\ []) do
    Material
    |> filter_status(Keyword.get(opts, :status))
    |> filter_search(Keyword.get(opts, :search))
    |> sort(Keyword.get(opts, :sort_by, :inserted_at), Keyword.get(opts, :sort_dir, :desc))
    |> Repo.all()
  end

  defp filter_status(query, nil), do: query
  defp filter_status(query, status), do: where(query, [m], m.status == ^to_string(status))

  defp filter_search(query, search) when search in [nil, ""], do: query

  defp filter_search(query, term) do
    pattern = "%#{term}%"
    where(query, [m], like(m.title, ^pattern) or like(m.author, ^pattern))
  end

  @sortable_fields ~w(title author kind status inserted_at)a

  defp sort(query, sort_by, sort_dir)
       when sort_by in @sortable_fields and sort_dir in [:asc, :desc] do
    order_by(query, [m], [{^sort_dir, field(m, ^sort_by)}])
  end

  defp sort(query, _sort_by, _sort_dir), do: order_by(query, [m], desc: m.inserted_at)

  def get_material!(id), do: Repo.get!(Material, id)

  @doc "Builds a changeset for form rendering."
  def change_material(%Material{} = material \\ %Material{}, attrs \\ %{}) do
    Material.changeset(material, attrs)
  end

  def create_material(attrs) do
    %Material{}
    |> Material.changeset(attrs)
    |> Repo.insert()
  end

  @doc "Updates a material's processing status/error, e.g. from `Equuleus.Workers.MaterialIngest`."
  def update_status(%Material{} = material, status, processing_error \\ nil) do
    material
    |> Material.changeset(%{status: status, processing_error: processing_error})
    |> Repo.update()
  end

  @doc """
  Hard-deletes a material along with its upload file (if any) and any
  ingested knowledge-base document — `documents.source_id` isn't a real
  foreign key, so it isn't cleaned up by cascade.
  """
  def delete_material(%Material{} = material) do
    :ok = RAG.delete_source_document(:material, material.id)
    if material.file_path, do: File.rm(material.file_path)
    Repo.delete(material)
  end

  @doc "PubSub topic for a material's ingestion progress; see `Equuleus.Workers.MaterialIngest`."
  def sync_topic(material_id), do: "material_ingest:#{material_id}"

  def subscribe_to_sync(material_id),
    do: Phoenix.PubSub.subscribe(@pubsub, sync_topic(material_id))

  def broadcast_sync(material_id, message),
    do: Phoenix.PubSub.broadcast(@pubsub, sync_topic(material_id), message)
end
