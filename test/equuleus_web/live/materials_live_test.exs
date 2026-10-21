defmodule EquuleusWeb.MaterialsLiveTest do
  # SQLite's Sandbox mode doesn't isolate concurrent transactions the way
  # Postgres does (see Equuleus.DataCase's moduledoc), so this runs serialized.
  use EquuleusWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Equuleus.Materials

  defp create_material!(attrs) do
    {:ok, material} =
      Materials.create_material(
        Enum.into(attrs, %{kind: :book, title: "The Intelligent Investor"})
      )

    material
  end

  test "lists tracked materials", %{conn: conn} do
    book = create_material!(%{})
    create_material!(%{kind: :article, title: "On Moats"})

    {:ok, view, _html} = live(conn, ~p"/materials")

    assert has_element?(view, "#materials-#{book.id}")
    refute has_element?(view, "#materials-empty")
  end

  test "shows an empty state with no materials", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/materials")

    assert has_element?(view, "#materials-empty")
  end

  test "search filters the list via push_patch", %{conn: conn} do
    book = create_material!(%{})
    article = create_material!(%{kind: :article, title: "On Moats"})

    {:ok, view, _html} = live(conn, ~p"/materials")

    view |> element("#material-search") |> render_keyup(%{"value" => "moats"})

    assert_patch(view, ~p"/materials?#{[search: "moats", sort_by: "title", sort_dir: "desc"]}")
    assert has_element?(view, "#materials-#{article.id}")
    refute has_element?(view, "#materials-#{book.id}")
  end

  test "clicking a column header toggles sort direction", %{conn: conn} do
    create_material!(%{})
    create_material!(%{kind: :article, title: "On Moats"})

    {:ok, view, _html} = live(conn, ~p"/materials")

    view |> element("button[phx-value-field=kind]") |> render_click()
    assert_patch(view, ~p"/materials?#{[sort_by: "kind", sort_dir: "asc"]}")

    view |> element("button[phx-value-field=kind]") |> render_click()
    assert_patch(view, ~p"/materials?#{[sort_by: "kind", sort_dir: "desc"]}")
  end

  test "filtering by status", %{conn: conn} do
    pending = create_material!(%{})
    ready = create_material!(%{kind: :article, title: "On Moats"})
    {:ok, _} = Materials.update_status(ready, :ready)

    {:ok, view, _html} = live(conn, ~p"/materials")

    view |> element("#filter-status-ready") |> render_click()
    assert has_element?(view, "#materials-#{ready.id}")
    refute has_element?(view, "#materials-#{pending.id}")
  end

  test "live-updates a row's status when the ingest worker broadcasts", %{conn: conn} do
    book = create_material!(%{})

    {:ok, view, _html} = live(conn, ~p"/materials")
    assert has_element?(view, "#materials-#{book.id} .badge", "pending")

    {:ok, _} = Materials.update_status(book, :ready)
    Materials.broadcast_sync(book.id, {:material_ingest, book.id, :done})

    assert has_element?(view, "#materials-#{book.id} .badge", "ready")
  end

  test "drops a row from a status filter it no longer matches after ingest", %{conn: conn} do
    book = create_material!(%{})

    {:ok, view, _html} = live(conn, ~p"/materials?status=pending")
    assert has_element?(view, "#materials-#{book.id}")

    {:ok, _} = Materials.update_status(book, :ready)
    Materials.broadcast_sync(book.id, {:material_ingest, book.id, :done})

    refute has_element?(view, "#materials-#{book.id}")
    assert has_element?(view, "#materials-empty")
  end

  test "set_add_mode ignores an unrecognized mode instead of crashing", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/materials")

    view |> element("#add-material-button") |> render_click()

    render_click(view, "set_add_mode", %{"mode" => "not_a_real_mode"})

    assert has_element?(view, "#add-material-modal[open]")
  end

  test "adding a material from a URL enqueues an ingestion job", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/materials")

    view |> element("#add-material-button") |> render_click()
    assert has_element?(view, "#add-material-modal[open]")

    view |> element("#add-mode-url") |> render_click()
    assert has_element?(view, "#add-material-url-form")

    view
    |> form("#add-material-url-form", %{
      "title" => "A Great Article",
      "source_url" => "https://example.com/article"
    })
    |> render_submit()

    refute has_element?(view, "#add-material-modal[open]")
    assert render(view) =~ "A Great Article"

    assert_enqueued(worker: Equuleus.Workers.MaterialIngest)
  end

  defp add_url_material(view, title) do
    view |> element("#add-material-button") |> render_click()
    view |> element("#add-mode-url") |> render_click()

    view
    |> form("#add-material-url-form", %{
      "title" => title,
      "source_url" => "https://example.com/article"
    })
    |> render_submit()
  end

  test "adding a material that doesn't match the status filter leaves the list alone", %{
    conn: conn
  } do
    {:ok, view, _html} = live(conn, ~p"/materials?status=ready")
    assert has_element?(view, "#materials-empty")

    html = add_url_material(view, "A Great Article")

    assert html =~ "Added A Great Article."
    refute has_element?(view, "#materials tr", "A Great Article")
    assert has_element?(view, "#materials-empty")
    assert_enqueued(worker: Equuleus.Workers.MaterialIngest)
  end

  test "adding a material only shows it when it matches the active search", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/materials?search=great")

    html = add_url_material(view, "Unrelated Piece")
    assert html =~ "Added Unrelated Piece."
    refute has_element?(view, "#materials tr", "Unrelated Piece")
    assert has_element?(view, "#materials-empty")

    add_url_material(view, "A GREAT Article")
    assert has_element?(view, "#materials tr", "A GREAT Article")
  end

  test "the upload Add button stays disabled until the file finishes uploading", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/materials")

    view |> element("#add-material-button") |> render_click()

    upload =
      file_input(view, "#add-material-upload-form", :material_file, [
        %{name: "notes.txt", content: "Some uploaded notes.", type: "text/plain"}
      ])

    render_upload(upload, "notes.txt", 50)
    assert has_element?(view, "#submit-add-material-upload[disabled]")

    render_upload(upload, "notes.txt", 50)
    refute has_element?(view, "#submit-add-material-upload[disabled]")
  end

  test "adding a material via file upload enqueues an ingestion job", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/materials")

    view |> element("#add-material-button") |> render_click()

    upload =
      file_input(view, "#add-material-upload-form", :material_file, [
        %{
          last_modified: 1_594_171_879_000,
          name: "notes.txt",
          content: "Some uploaded notes.",
          size: 20,
          type: "text/plain"
        }
      ])

    assert render_upload(upload, "notes.txt") =~ "notes.txt"

    view
    |> form("#add-material-upload-form", %{"title" => "My Notes", "kind" => "note"})
    |> render_submit()

    refute has_element?(view, "#add-material-modal[open]")
    assert render(view) =~ "My Notes"

    assert_enqueued(worker: Equuleus.Workers.MaterialIngest)
  end

  test "uploaded files are stored relative to the configured materials_dir, not priv/uploads", %{
    conn: conn
  } do
    {:ok, view, _html} = live(conn, ~p"/materials")

    view |> element("#add-material-button") |> render_click()

    upload =
      file_input(view, "#add-material-upload-form", :material_file, [
        %{
          last_modified: 1_594_171_879_000,
          name: "report.txt",
          content: "Report contents.",
          size: 16,
          type: "text/plain"
        }
      ])

    render_upload(upload, "report.txt")

    view
    |> form("#add-material-upload-form", %{"title" => "Report", "kind" => "note"})
    |> render_submit()

    material = Materials.list_materials() |> Enum.find(&(&1.title == "Report"))
    assert material

    # Stored path is relative (a bare filename), not an absolute priv/uploads path.
    assert Path.type(material.file_path) == :relative
    refute material.file_path =~ "priv/uploads"

    # The file physically lands under the configured materials directory and
    # resolves via absolute_path/1.
    resolved = Materials.absolute_path(material.file_path)
    assert resolved == Path.join(Materials.materials_dir(), material.file_path)
    assert File.read!(resolved) == "Report contents."
  end

  test "deleting a material removes its row and shows the empty state", %{conn: conn} do
    material = create_material!(%{})

    {:ok, view, _html} = live(conn, ~p"/materials")

    view |> element("button[phx-click=delete][phx-value-id='#{material.id}']") |> render_click()

    refute has_element?(view, "#materials-#{material.id}")
    assert has_element?(view, "#materials-empty")
  end

  test "deleting a material already deleted from another tab shows a flash instead of crashing",
       %{conn: conn} do
    material = create_material!(%{})
    {:ok, view, _html} = live(conn, ~p"/materials")

    {:ok, _} = Materials.delete_material(material)

    render_click(view, "delete", %{"id" => to_string(material.id)})

    assert render(view) =~ "no longer exists"
  end
end
