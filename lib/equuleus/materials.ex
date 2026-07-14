defmodule Equuleus.Materials do
  @moduledoc """
  Tracked learning materials (books/articles/notes/URLs): CRUD plus the
  processing lifecycle (`:pending -> :processing -> :ready | :error`) driven
  by `Equuleus.Workers.MaterialIngest`.
  """

  import Ecto.Query, warn: false

  alias Equuleus.Config
  alias Equuleus.Materials.Material
  alias Equuleus.Paths
  alias Equuleus.RAG
  alias Equuleus.Repo
  alias Equuleus.Settings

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

    case absolute_path(material.file_path) do
      nil -> :ok
      path -> File.rm(path)
    end

    Repo.delete(material)
  end

  # --- Materials storage directory (Phase 4.3) -----------------------------

  # `module`/`key` under which `materials_dir` and its legacy-directory list
  # are stored in `Equuleus.Settings`, via the same `Equuleus.Config`
  # convention every other DB-backed override uses.
  @materials_dir_key {__MODULE__, :materials_dir}
  @legacy_dirs_key {__MODULE__, :legacy_dirs}

  @doc """
  The absolute directory under which uploaded material files are stored.

  Resolution: an explicit `materials_dir` override in `Equuleus.Settings`
  (set from the Settings UI, see `EquuleusWeb.SettingsLive`) → `Application`
  config (used in `:test`) → `Equuleus.Paths.default_materials_dir/0` (the
  OS user-data dir). The directory is created on demand.

  This is a **per-database** setting: it lives in the current SQLite
  database's `settings` table, so switching databases (Phase 4.2) uses that
  database's own configured directory, falling back to the OS default. That
  pairing is deliberate — `Material.file_path` values are stored *relative*
  to this directory (see `absolute_path/1`), so a relative path is only
  meaningful alongside the database row that recorded it.
  """
  @spec materials_dir() :: Path.t()
  def materials_dir do
    dir =
      case Config.get(__MODULE__, :materials_dir) do
        blank when blank in [nil, ""] -> Paths.default_materials_dir()
        dir -> dir
      end

    File.mkdir_p!(dir)
    dir
  end

  @doc """
  Resolves a `Material.file_path` (stored relative to `materials_dir/0`) to
  an absolute path.

  The stored path is joined onto the current `materials_dir/0`. If nothing
  exists there, each previously-configured directory (recorded when the user
  changed `materials_dir` but chose to *leave files in place*, see
  `change_materials_dir/2`) is tried in turn — this is what keeps old files
  resolvable after the directory setting moves without the files following.
  An already-absolute path (e.g. a row not yet touched by the relocation
  migration) is returned unchanged. `nil` maps to `nil`.

  When no candidate exists on disk (a brand-new upload not yet written, or a
  genuinely missing file) the join onto the *current* `materials_dir/0` is
  returned, so callers writing a new file or reporting a missing one get the
  canonical location.
  """
  @spec absolute_path(String.t() | nil) :: Path.t() | nil
  def absolute_path(nil), do: nil

  def absolute_path(file_path) when is_binary(file_path) do
    if Path.type(file_path) == :absolute do
      file_path
    else
      current = materials_dir()
      default = Path.join(current, file_path)

      [current | legacy_dirs()]
      |> Enum.map(&Path.join(&1, file_path))
      |> Enum.find(default, &File.exists?/1)
    end
  end

  @doc """
  Directories that previously held materials and may still contain files the
  user chose to leave in place (see `change_materials_dir/2`). Consulted by
  `absolute_path/1` as a fallback.
  """
  @spec legacy_dirs() :: [Path.t()]
  def legacy_dirs, do: Settings.get(settings_key(@legacy_dirs_key), [])

  @doc """
  Persists a new `materials_dir` setting and reconciles existing files.

    * `:move` — copies every file referenced by a material into `new_dir`
      (verifying each copy by SHA-256 before deleting the original), then
      switches the setting and clears the legacy-directory list. Returns
      `{:error, reason}` without switching if any copy fails verification.
    * `:leave` — switches the setting but leaves existing files where they
      are, recording the old directory so `absolute_path/1` still resolves
      them.

  A no-op (`:ok`) when `new_dir` already equals the current directory.
  """
  @spec change_materials_dir(Path.t(), :move | :leave) :: :ok | {:error, term()}
  def change_materials_dir(new_dir, mode) when mode in [:move, :leave] do
    old_dir = materials_dir()
    new_dir = Path.expand(new_dir)
    File.mkdir_p!(new_dir)

    cond do
      new_dir == old_dir ->
        :ok

      mode == :leave ->
        push_legacy_dir(old_dir)
        put_materials_dir(new_dir)
        :ok

      mode == :move ->
        with :ok <- move_material_files(new_dir) do
          put_materials_dir(new_dir)
          clear_legacy_dirs()
          :ok
        end
    end
  end

  @doc false
  # Exposed for the Settings UI / tests; writes the raw setting without any
  # file reconciliation. Prefer `change_materials_dir/2` for user-driven
  # changes.
  def put_materials_dir(dir) do
    Settings.put(settings_key(@materials_dir_key), Path.expand(dir))
  end

  defp move_material_files(new_dir) do
    Material
    |> where([m], not is_nil(m.file_path))
    |> select([m], m.file_path)
    |> Repo.all()
    |> Enum.reduce_while(:ok, fn rel, :ok ->
      src = absolute_path(rel)
      dest = Path.join(new_dir, rel)

      cond do
        is_nil(src) or not File.exists?(src) -> {:cont, :ok}
        Path.expand(src) == Path.expand(dest) -> {:cont, :ok}
        true -> handle_move(src, dest)
      end
    end)
  end

  defp handle_move(src, dest) do
    case move_file(src, dest) do
      :ok -> {:cont, :ok}
      {:error, _} = error -> {:halt, error}
    end
  end

  @doc false
  # Copy `src` to `dest`, verify the copy by content hash, then delete the
  # original. Shared by `change_materials_dir/2` and the relocation
  # migration (`Equuleus.Materials.StorageMigration`).
  def move_file(src, dest) do
    File.mkdir_p!(Path.dirname(dest))

    with {:ok, _bytes} <- File.copy(src, dest),
         true <- files_identical?(src, dest) do
      File.rm(src)
      :ok
    else
      _ -> {:error, {:copy_failed, src, dest}}
    end
  end

  defp files_identical?(a, b) do
    hash(a) == hash(b)
  end

  defp hash(path), do: :crypto.hash(:sha256, File.read!(path))

  defp push_legacy_dir(dir) do
    Settings.put(settings_key(@legacy_dirs_key), Enum.uniq([dir | legacy_dirs()]))
  end

  defp clear_legacy_dirs do
    Settings.put(settings_key(@legacy_dirs_key), [])
  end

  defp settings_key({module, key}), do: Config.settings_key(module, key)

  @doc "PubSub topic for a material's ingestion progress; see `Equuleus.Workers.MaterialIngest`."
  def sync_topic(material_id), do: "material_ingest:#{material_id}"

  def subscribe_to_sync(material_id),
    do: Phoenix.PubSub.subscribe(@pubsub, sync_topic(material_id))

  def broadcast_sync(material_id, message),
    do: Phoenix.PubSub.broadcast(@pubsub, sync_topic(material_id), message)
end
