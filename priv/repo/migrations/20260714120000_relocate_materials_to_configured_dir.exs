defmodule Equuleus.Repo.Migrations.RelocateMaterialsToConfiguredDir do
  use Ecto.Migration

  # Data-only migration (no schema change): move existing uploads out of the
  # legacy `priv/uploads/` location into the configured materials directory
  # and rewrite `materials.file_path` to be relative to it. Storing files
  # under `priv/uploads/` was a bug for the desktop app: `:code.priv_dir/1`
  # resolves inside the release bundle, which is read-only on macOS and wiped
  # on update.
  #
  # The logic is frozen in `Relocation` below instead of calling app code, so
  # later refactors of `Equuleus.Materials`/`Equuleus.Settings` can't break
  # fresh installs replaying this migration.
  #
  # DDL transaction disabled: this does filesystem I/O (copy/verify/delete)
  # rather than schema changes, so there's nothing to roll back atomically,
  # and we don't want a long-held write transaction while moving files.
  @disable_ddl_transaction true
  @disable_migration_lock true

  defmodule Relocation do
    @moduledoc false

    import Ecto.Query

    @materials_dir_setting "Equuleus.Materials.materials_dir"
    @hash_chunk_bytes 64 * 1024

    # Rewrites absolute `materials.file_path` values to their basename and
    # moves each file into `target_dir` (resolved only when there is
    # something to move). Idempotent: relative paths are left untouched and
    # a missing source file only gets its path rewritten.
    def run(repo, target_dir \\ nil) do
      rows =
        from(m in "materials", where: not is_nil(m.file_path), select: {m.id, m.file_path})
        |> repo.all()
        |> Enum.filter(fn {_id, path} -> Path.type(path) == :absolute end)

      if rows != [] do
        target_dir = target_dir || materials_dir(repo)
        File.mkdir_p!(target_dir)

        Enum.each(rows, fn {id, file_path} ->
          relative = Path.basename(file_path)
          relocate_file(file_path, Path.join(target_dir, relative))
          repo.update_all(from(m in "materials", where: m.id == ^id), set: [file_path: relative])
        end)
      end

      :ok
    end

    defp materials_dir(repo) do
      setting =
        from(s in "settings", where: s.key == ^@materials_dir_setting, select: s.value)
        |> repo.one()
        |> case do
          nil -> nil
          json -> Jason.decode!(json)
        end

      configured =
        :equuleus |> Application.get_env(Equuleus.Materials, []) |> Keyword.get(:materials_dir)

      case setting || configured do
        blank when blank in [nil, ""] ->
          :user_data |> :filename.basedir(~c"Equuleus") |> to_string() |> Path.join("materials")

        dir ->
          dir
      end
    end

    defp relocate_file(src, dest) do
      cond do
        not File.exists?(src) -> :ok
        Path.expand(src) == Path.expand(dest) -> :ok
        true -> move_file!(src, dest)
      end
    end

    defp move_file!(src, dest) do
      File.mkdir_p!(Path.dirname(dest))
      File.cp!(src, dest)

      if hash(src) == hash(dest) do
        File.rm!(src)
      else
        raise "materials relocation failed: copy of #{src} to #{dest} didn't verify"
      end
    end

    defp hash(path) do
      path
      |> File.stream!(@hash_chunk_bytes)
      |> Enum.reduce(:crypto.hash_init(:sha256), &:crypto.hash_update(&2, &1))
      |> :crypto.hash_final()
    end
  end

  def up do
    Relocation.run(repo())
  end

  def down do
    # Irreversible: files have physically moved and old absolute paths are
    # gone. `Equuleus.Materials.absolute_path/1` still resolves the relative
    # paths, so there's nothing to undo.
    :ok
  end
end
