defmodule Equuleus.Materials do
  @moduledoc """
  Tracked learning materials (books/articles/notes/URLs): CRUD plus the
  processing lifecycle (`:pending -> :processing -> :ready | :error`) driven
  by `Equuleus.Workers.MaterialIngest`.
  """

  import Ecto.Query, warn: false
  import Equuleus.EctoHelpers, only: [like_escaped: 2]

  alias Equuleus.Config
  alias Equuleus.EctoHelpers
  alias Equuleus.Materials.Material
  alias Equuleus.Paths
  alias Equuleus.RAG
  alias Equuleus.Repo
  alias Equuleus.Settings
  alias Equuleus.Workers.MaterialIngest

  @pubsub Equuleus.PubSub

  # Chunk size for stream-hashing material files during verified moves.
  @hash_chunk_bytes 64 * 1024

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
    pattern = EctoHelpers.contains_pattern(term)
    where(query, [m], like_escaped(m.title, ^pattern) or like_escaped(m.author, ^pattern))
  end

  @sortable_fields ~w(title author kind status inserted_at)a

  defp sort(query, sort_by, sort_dir)
       when sort_by in @sortable_fields and sort_dir in [:asc, :desc] do
    order_by(query, [m], [{^sort_dir, field(m, ^sort_by)}])
  end

  defp sort(query, _sort_by, _sort_dir), do: order_by(query, [m], desc: m.inserted_at)

  def get_material!(id), do: Repo.get!(Material, id)

  @doc """
  Fetches a material by id, or `nil` if it doesn't exist — for call sites
  driven by a client-supplied id (e.g. a LiveView event's `"id"` param)
  where a stale/deleted id (common with two tabs open) should be handled
  gracefully rather than crash the process like `get_material!/1`.
  """
  @spec get_material(String.t() | integer()) :: Material.t() | nil
  def get_material(id), do: Repo.get(Material, id)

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

  Ordering: drop the knowledge-base document and DB row first, then
  best-effort remove the file. That way a failed `File.rm` cannot leave a
  live material pointing at a deleted path; an orphaned file is preferable
  to a dangling row. Missing files (`:enoent`) are treated as success.
  """
  def delete_material(%Material{} = material) do
    path = absolute_path(material.file_path)

    with :ok <- RAG.delete_source_document(:material, material.id),
         {:ok, deleted} <- Repo.delete(material) do
      :ok = remove_material_file(path)
      {:ok, deleted}
    end
  end

  defp remove_material_file(nil), do: :ok

  defp remove_material_file(path) do
    case File.rm(path) do
      :ok -> :ok
      # Already gone (e.g. user moved it) — the row is what mattered.
      {:error, :enoent} -> :ok
      # DB row is already gone; don't fail the whole delete over a stuck file.
      {:error, _reason} -> :ok
    end
  end

  @doc """
  (Re-)enqueues `Equuleus.Workers.MaterialIngest` for one material: resets
  it to `:pending` with its processing error cleared and inserts the job in
  one transaction. Parallels `Equuleus.Companies.enqueue_sync/1` so
  LiveViews don't call `Oban.insert` directly. Oban's unique constraint (per
  `material_id`, ~10 min) dedupes double-clicks.
  """
  @spec enqueue_ingest(Material.t()) :: {:ok, Material.t()} | {:error, term()}
  def enqueue_ingest(%Material{} = material) do
    Ecto.Multi.new()
    |> Ecto.Multi.update(
      :material,
      Material.changeset(material, %{status: :pending, processing_error: nil})
    )
    |> Oban.insert(:job, MaterialIngest.new(%{"material_id" => material.id}))
    |> Repo.transaction()
    |> case do
      {:ok, %{material: material}} -> {:ok, material}
      {:error, _step, reason, _changes} -> {:error, reason}
    end
  end

  # Settings keys for the materials directory and its legacy-directory list.
  @materials_dir_key {__MODULE__, :materials_dir}
  @legacy_dirs_key {__MODULE__, :legacy_dirs}

  @doc """
  Absolute directory for uploaded material files.

  Resolution: `Equuleus.Settings` override → `Application` config →
  `Equuleus.Paths.default_materials_dir/0`. Created on demand.

  Per-database: lives in the current SQLite `settings` table, so a
  database switch uses that database's directory. `Material.file_path`
  values are relative to this directory (see `absolute_path/1`).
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
  # original. Public only so tests can exercise the verification directly.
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

  # Stream the file in chunks so verifying a multi-MB copy doesn't spike
  # BEAM memory with two full `File.read!` binaries.
  defp hash(path) do
    path
    |> File.stream!([], @hash_chunk_bytes)
    |> Enum.reduce(:crypto.hash_init(:sha256), fn chunk, acc ->
      :crypto.hash_update(acc, chunk)
    end)
    |> :crypto.hash_final()
  end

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

  @doc "Undoes `subscribe_to_sync/1` for `material_id`."
  def unsubscribe_from_sync(material_id),
    do: Phoenix.PubSub.unsubscribe(@pubsub, sync_topic(material_id))

  def broadcast_sync(material_id, message),
    do: Phoenix.PubSub.broadcast(@pubsub, sync_topic(material_id), message)
end
