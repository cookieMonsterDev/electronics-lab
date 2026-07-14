defmodule Equuleus.Repo.Migrations.RelocateMaterialsToConfiguredDir do
  use Ecto.Migration

  # Data-only migration (no schema change): move existing uploads out of the
  # legacy `priv/uploads/` location into the configured materials directory
  # and rewrite `materials.file_path` to be relative to it. See
  # `Equuleus.Materials.StorageMigration` for the mechanics and rationale.
  #
  # DDL transaction disabled: this does filesystem I/O (copy/verify/delete)
  # rather than schema changes, so there's nothing to roll back atomically,
  # and we don't want a long-held write transaction while moving files.
  @disable_ddl_transaction true
  @disable_migration_lock true

  def up do
    Equuleus.Materials.StorageMigration.run(target_dir: Equuleus.Materials.materials_dir())
  end

  def down do
    # Irreversible: files have physically moved and old absolute paths are
    # gone. `absolute_path/1` still resolves the relative paths, so there's
    # nothing to undo.
    :ok
  end
end
