defmodule Equuleus.MaterialsTest do
  # SQLite's Sandbox mode doesn't isolate concurrent transactions the way
  # Postgres does (see Equuleus.DataCase's moduledoc), so this runs serialized.
  use Equuleus.DataCase, async: false

  alias Equuleus.Materials
  alias Equuleus.RAG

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
end
