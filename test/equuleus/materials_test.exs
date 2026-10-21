defmodule Equuleus.MaterialsTest do
  # SQLite's Sandbox mode doesn't isolate concurrent transactions the way
  # Postgres does (see Equuleus.DataCase's moduledoc), so this runs serialized.
  use Equuleus.DataCase, async: false

  alias Equuleus.Config
  alias Equuleus.Materials
  alias Equuleus.RAG

  # `materials_dir`/`legacy_dirs` are stored under fixed keys, so the Settings
  # ETS cache leaks across tests unless we clear it. DB writes are rolled
  # back by the sandbox; the cache is not.
  setup do
    Equuleus.Settings.clear_cache()
    on_exit(&Equuleus.Settings.clear_cache/0)
    :ok
  end

  defp material_attrs(attrs) do
    Enum.into(attrs, %{kind: :book, title: "The Intelligent Investor"})
  end

  test "create_material/1 defaults status to pending" do
    assert {:ok, material} = Materials.create_material(material_attrs(%{}))
    assert material.status == :pending
  end

  test "create_material/1 requires kind and title" do
    assert {:error, changeset} = Materials.create_material(%{})
    assert %{kind: ["can't be blank"], title: ["can't be blank"]} = errors_on(changeset)
  end

  test "create_material/1 only accepts public http(s) source URLs with a host" do
    for url <- [
          "example.com/a",
          "javascript:alert(1)",
          "file:///etc/passwd",
          "https://",
          "http://localhost:4000/admin",
          "http://192.168.1.1/",
          "http://169.254.169.254/latest/meta-data"
        ] do
      assert {:error, changeset} =
               Materials.create_material(material_attrs(%{kind: :url, source_url: url}))

      assert %{source_url: ["must be a public http(s) URL"]} = errors_on(changeset)
    end

    assert {:ok, _} =
             Materials.create_material(
               material_attrs(%{kind: :url, source_url: "https://example.com/a"})
             )
  end

  test "list_materials/1 filters by search across title and author" do
    {:ok, book} =
      Materials.create_material(material_attrs(%{author: "Benjamin Graham"}))

    {:ok, _article} =
      Materials.create_material(
        material_attrs(%{kind: :article, title: "On Moats", author: "Warren Buffett"})
      )

    assert [found] = Materials.list_materials(search: "intelligent")
    assert found.id == book.id

    assert [found] = Materials.list_materials(search: "graham")
    assert found.id == book.id
  end

  test "list_materials/1 treats %, _ and \\ in the search term literally" do
    {:ok, discount} = Materials.create_material(material_attrs(%{title: "50% off_season"}))
    {:ok, _other} = Materials.create_material(material_attrs(%{title: "500 offseason"}))
    {:ok, path} = Materials.create_material(material_attrs(%{title: ~S"C:\notes"}))

    assert [found] = Materials.list_materials(search: "50%")
    assert found.id == discount.id

    assert [found] = Materials.list_materials(search: "off_")
    assert found.id == discount.id

    assert [found] = Materials.list_materials(search: ~S":\n")
    assert found.id == path.id

    assert Materials.list_materials(search: "\\") |> Enum.map(& &1.id) == [path.id]
  end

  test "list_materials/1 filters by status and sorts" do
    {:ok, book} = Materials.create_material(material_attrs(%{title: "A Book"}))

    {:ok, article} =
      Materials.create_material(material_attrs(%{kind: :article, title: "Z Article"}))

    {:ok, ready} = Materials.update_status(article, :ready)

    assert Materials.list_materials(status: :pending) |> Enum.map(& &1.id) == [book.id]
    assert Materials.list_materials(status: :ready) |> Enum.map(& &1.id) == [ready.id]

    assert Materials.list_materials(sort_by: :title, sort_dir: :asc) |> Enum.map(& &1.title) ==
             ["A Book", "Z Article"]
  end

  test "update_status/3 sets status and processing_error" do
    {:ok, material} = Materials.create_material(material_attrs(%{}))

    assert {:ok, errored} = Materials.update_status(material, :error, "boom")
    assert errored.status == :error
    assert errored.processing_error == "boom"

    assert {:ok, ready} = Materials.update_status(errored, :ready)
    assert ready.status == :ready
    assert ready.processing_error == nil
  end

  test "delete_material/1 removes the material, its file, and its ingested document" do
    tmp_path = Path.join(System.tmp_dir!(), "material-#{System.unique_integer([:positive])}.txt")
    File.write!(tmp_path, "Some material text.")

    {:ok, material} =
      Materials.create_material(material_attrs(%{title: "A note", file_path: tmp_path}))

    Req.Test.stub(Equuleus.LLM.Backend.Ollama, fn conn ->
      Req.Test.json(conn, %{"embeddings" => [List.duplicate(0.1, 768)]})
    end)

    {:ok, {_document, :inserted}} = RAG.ingest_material(material, "Some material text.")
    assert RAG.material_document(material.id)

    assert {:ok, _} = Materials.delete_material(material)

    assert_raise Ecto.NoResultsError, fn -> Materials.get_material!(material.id) end
    refute File.exists?(tmp_path)
    refute RAG.material_document(material.id)
  end

  test "delete_material/1 succeeds when the upload file is already gone" do
    missing = Path.join(System.tmp_dir!(), "missing-#{System.unique_integer([:positive])}.txt")

    {:ok, material} =
      Materials.create_material(material_attrs(%{title: "Gone file", file_path: missing}))

    assert {:ok, _} = Materials.delete_material(material)
    assert_raise Ecto.NoResultsError, fn -> Materials.get_material!(material.id) end
  end

  test "enqueue_ingest/1 resets the material to pending and inserts a MaterialIngest job" do
    {:ok, material} = Materials.create_material(material_attrs(%{}))
    {:ok, material} = Materials.update_status(material, :error, "boom")

    assert {:ok, %Materials.Material{} = reset} = Materials.enqueue_ingest(material)
    assert reset.status == :pending
    assert reset.processing_error == nil
    assert Materials.get_material!(material.id).status == :pending

    assert_enqueued(
      worker: Equuleus.Workers.MaterialIngest,
      args: %{"material_id" => material.id}
    )
  end

  describe "move_file/2 stream-hash verification" do
    @tag :tmp_dir
    test "copies, verifies via streamed SHA-256, and removes the source", %{tmp_dir: tmp_dir} do
      src = Path.join(tmp_dir, "src.bin")
      dest = Path.join(tmp_dir, "dest.bin")
      # Large enough to exercise multi-chunk hashing (chunk size is 64KiB).
      contents = :crypto.strong_rand_bytes(70_000)
      File.write!(src, contents)

      assert :ok = Materials.move_file(src, dest)
      refute File.exists?(src)
      assert File.read!(dest) == contents
    end
  end

  describe "materials_dir/0" do
    test "defaults to the configured (test) directory and creates it" do
      dir = Materials.materials_dir()
      assert dir == Path.expand(Config.get(Materials, :materials_dir))
      assert File.dir?(dir)
    end

    @tag :tmp_dir
    test "reflects an override written to settings", %{tmp_dir: tmp_dir} do
      custom = Path.join(tmp_dir, "custom-materials")
      Materials.put_materials_dir(custom)

      assert Materials.materials_dir() == Path.expand(custom)
      assert File.dir?(Path.expand(custom))
    end
  end

  describe "absolute_path/1" do
    test "returns nil for nil" do
      assert Materials.absolute_path(nil) == nil
    end

    test "passes an already-absolute path through unchanged" do
      abs = Path.join(System.tmp_dir!(), "already-absolute.txt")
      assert Materials.absolute_path(abs) == abs
    end

    @tag :tmp_dir
    test "joins a relative path onto the current materials_dir", %{tmp_dir: tmp_dir} do
      Materials.put_materials_dir(tmp_dir)
      assert Materials.absolute_path("book.pdf") == Path.join(Path.expand(tmp_dir), "book.pdf")
    end

    @tag :tmp_dir
    test "falls back to a legacy directory when the file isn't under the current one",
         %{tmp_dir: tmp_dir} do
      old_dir = Path.join(tmp_dir, "old")
      new_dir = Path.join(tmp_dir, "new")
      File.mkdir_p!(old_dir)
      File.mkdir_p!(new_dir)

      # Simulate a file left in the old directory after a "leave in place"
      # directory change.
      File.write!(Path.join(old_dir, "left.txt"), "still here")

      Materials.put_materials_dir(old_dir)
      # Change to new_dir, leaving files where they are — records old_dir as legacy.
      :ok = Materials.change_materials_dir(new_dir, :leave)

      assert Materials.materials_dir() == Path.expand(new_dir)
      assert Path.expand(old_dir) in Materials.legacy_dirs()

      # Resolves the left-behind file via the legacy directory…
      assert Materials.absolute_path("left.txt") == Path.join(Path.expand(old_dir), "left.txt")
      # …but a non-existent file resolves to the current directory.
      assert Materials.absolute_path("missing.txt") ==
               Path.join(Path.expand(new_dir), "missing.txt")
    end
  end

  describe "change_materials_dir/2" do
    @tag :tmp_dir
    test "is a no-op when the directory doesn't change", %{tmp_dir: tmp_dir} do
      Materials.put_materials_dir(tmp_dir)
      assert :ok = Materials.change_materials_dir(tmp_dir, :move)
      assert Materials.materials_dir() == Path.expand(tmp_dir)
    end

    @tag :tmp_dir
    test "move mode copies referenced files, verifies them, and deletes originals",
         %{tmp_dir: tmp_dir} do
      old_dir = Path.join(tmp_dir, "old")
      new_dir = Path.join(tmp_dir, "new")
      File.mkdir_p!(old_dir)
      Materials.put_materials_dir(old_dir)

      # A material whose relative file lives under the old directory.
      rel = "42-report.txt"
      File.write!(Path.join(old_dir, rel), "annual report")

      {:ok, material} =
        Materials.create_material(material_attrs(%{title: "Report", file_path: rel}))

      assert :ok = Materials.change_materials_dir(new_dir, :move)

      assert Materials.materials_dir() == Path.expand(new_dir)
      # File physically moved: gone from old, present in new, contents intact.
      refute File.exists?(Path.join(old_dir, rel))
      assert File.read!(Path.join(Path.expand(new_dir), rel)) == "annual report"
      # The stored relative path is unchanged and still resolves.
      material = Materials.get_material!(material.id)
      assert material.file_path == rel
      assert Materials.absolute_path(rel) == Path.join(Path.expand(new_dir), rel)
      # Legacy dirs cleared after a successful move.
      assert Materials.legacy_dirs() == []
    end

    @tag :tmp_dir
    test "leave mode keeps files in place and records the old directory", %{tmp_dir: tmp_dir} do
      old_dir = Path.join(tmp_dir, "old")
      new_dir = Path.join(tmp_dir, "new")
      File.mkdir_p!(old_dir)
      Materials.put_materials_dir(old_dir)

      rel = "note.txt"
      File.write!(Path.join(old_dir, rel), "keep me")

      assert :ok = Materials.change_materials_dir(new_dir, :leave)

      assert Materials.materials_dir() == Path.expand(new_dir)
      assert File.exists?(Path.join(old_dir, rel))
      assert Path.expand(old_dir) in Materials.legacy_dirs()
      assert Materials.absolute_path(rel) == Path.join(Path.expand(old_dir), rel)
    end
  end
end
