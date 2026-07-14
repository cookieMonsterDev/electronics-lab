defmodule Equuleus.Materials.StorageMigration do
  @moduledoc """
  One-off relocation of material uploads from the legacy `priv/uploads/`
  location (where `Material.file_path` was stored as an absolute path
  pointing inside the app's `priv` directory) into the configured
  materials directory, with `Material.file_path` rewritten to be *relative*
  to that directory (see `Equuleus.Materials.absolute_path/1`).

  Storing files under `priv/uploads/` was a correctness bug for the desktop
  app: `:code.priv_dir/1` resolves inside the release bundle, which is
  read-only on macOS and wiped on update. This module moves the files out
  to the user-owned materials directory and is invoked from the Ecto
  migration `Equuleus.Repo.Migrations.RelocateMaterialsToConfiguredDir`.

  It is idempotent and safe on a fresh database: rows whose `file_path` is
  already relative are left untouched, and "no materials at all" is a no-op
  rather than an error. Files are physically moved (copy → verify by
  SHA-256 → delete original) so nothing is left behind at the old location.
  Because it operates over the raw `materials` table via schemaless queries,
  it stays stable regardless of later changes to the `Material` schema.
  """

  import Ecto.Query

  alias Equuleus.Materials

  @doc """
  Rewrites absolute `materials.file_path` values to be relative to
  `:target_dir` and moves the underlying files there.

  Options:

    * `:target_dir` (required) — the directory files are moved into and
      paths are made relative to.
    * `:repo` (default `Equuleus.Repo`) — the repo to operate through.

  Returns `:ok`.
  """
  @spec run(keyword()) :: :ok
  def run(opts) do
    repo = Keyword.get(opts, :repo, Equuleus.Repo)
    target_dir = Keyword.fetch!(opts, :target_dir)
    File.mkdir_p!(target_dir)

    from(m in "materials", where: not is_nil(m.file_path), select: {m.id, m.file_path})
    |> repo.all()
    |> Enum.each(fn {id, file_path} ->
      if absolute?(file_path) do
        relative = Path.basename(file_path)
        dest = Path.join(target_dir, relative)
        relocate_file(file_path, dest)

        repo.update_all(
          from(m in "materials", where: m.id == ^id),
          set: [file_path: relative]
        )
      end
    end)

    :ok
  end

  defp absolute?(path), do: Path.type(path) == :absolute

  defp relocate_file(src, dest) do
    cond do
      not File.exists?(src) ->
        # The file is already gone (deleted, or a previous partial run moved
        # it): nothing to move, we still rewrite the path so the row is
        # consistent.
        :ok

      Path.expand(src) == Path.expand(dest) ->
        :ok

      true ->
        case Materials.move_file(src, dest) do
          :ok -> :ok
          {:error, reason} -> raise "materials relocation failed: #{inspect(reason)}"
        end
    end
  end
end
