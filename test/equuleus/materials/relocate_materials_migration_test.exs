defmodule Equuleus.Materials.RelocateMaterialsMigrationTest do
  # Exercises the real file-manipulation code against actual `File`
  # operations in temp directories — not mocks — since this is exactly the
  # kind of data migration that looks right on paper and corrupts data in
  # practice. SQLite Sandbox isn't concurrency-isolated, so serialize.
  use Equuleus.DataCase, async: false

  alias Equuleus.Materials

  setup_all do
    # Migration files aren't part of the compiled app (so the module is only
    # known at runtime, passed via context); load it unless a migrator run in
    # this VM already did.
    relocation = Equuleus.Repo.Migrations.RelocateMaterialsToConfiguredDir.Relocation

    unless Code.ensure_loaded?(relocation) do
      Repo
      |> Ecto.Migrator.migrations_path()
      |> Path.join("20260714120000_relocate_materials_to_configured_dir.exs")
      |> Code.compile_file()
    end

    {:ok, relocation: relocation}
  end

  defp create_material!(attrs) do
    {:ok, material} =
      Materials.create_material(Enum.into(attrs, %{kind: :book, title: "Doc"}))

    material
  end

  @tag :tmp_dir
  test "rewrites absolute paths to relative and physically moves files", %{
    tmp_dir: tmp_dir,
    relocation: relocation
  } do
    legacy_dir = Path.join(tmp_dir, "priv_uploads")
    target_dir = Path.join(tmp_dir, "materials")
    File.mkdir_p!(legacy_dir)

    abs_path = Path.join(legacy_dir, "99-book.pdf")
    File.write!(abs_path, "pdf bytes")

    material = create_material!(%{title: "Book", file_path: abs_path})

    assert :ok = relocation.run(Repo, target_dir)

    # Path rewritten to be relative (just the basename).
    reloaded = Materials.get_material!(material.id)
    assert reloaded.file_path == "99-book.pdf"

    # File physically moved: gone from the legacy location, present in the
    # target with identical contents.
    refute File.exists?(abs_path)
    moved = Path.join(target_dir, "99-book.pdf")
    assert File.exists?(moved)
    assert File.read!(moved) == "pdf bytes"
  end

  @tag :tmp_dir
  test "is a no-op with no materials", %{tmp_dir: tmp_dir, relocation: relocation} do
    target_dir = Path.join(tmp_dir, "materials")
    assert :ok = relocation.run(Repo, target_dir)
    refute File.exists?(target_dir)
  end

  @tag :tmp_dir
  test "leaves already-relative paths untouched", %{tmp_dir: tmp_dir, relocation: relocation} do
    target_dir = Path.join(tmp_dir, "materials")
    material = create_material!(%{title: "Already relative", file_path: "already.txt"})

    assert :ok = relocation.run(Repo, target_dir)

    assert Materials.get_material!(material.id).file_path == "already.txt"
  end

  @tag :tmp_dir
  test "ignores materials without a file_path (e.g. URL materials)", %{
    tmp_dir: tmp_dir,
    relocation: relocation
  } do
    target_dir = Path.join(tmp_dir, "materials")

    material =
      create_material!(%{kind: :url, title: "A URL", source_url: "https://example.com"})

    assert :ok = relocation.run(Repo, target_dir)
    assert Materials.get_material!(material.id).file_path == nil
  end

  @tag :tmp_dir
  test "handles a missing source file gracefully — rewrites the path, doesn't crash",
       %{tmp_dir: tmp_dir, relocation: relocation} do
    legacy_dir = Path.join(tmp_dir, "priv_uploads")
    target_dir = Path.join(tmp_dir, "materials")
    abs_path = Path.join(legacy_dir, "gone.txt")

    # Note: the file was never created — it's already missing.
    material = create_material!(%{title: "Missing file", file_path: abs_path})

    assert :ok = relocation.run(Repo, target_dir)

    assert Materials.get_material!(material.id).file_path == "gone.txt"
  end
end
