defmodule EquuleusWeb.MaterialLiveTest do
  # SQLite's Sandbox mode doesn't isolate concurrent transactions the way
  # Postgres does (see Equuleus.DataCase's moduledoc), so this runs serialized.
  use EquuleusWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Equuleus.Materials
  alias Equuleus.RAG

  setup do
    {:ok, material} = Materials.create_material(%{kind: :book, title: "The Intelligent Investor"})
    %{material: material}
  end

  test "renders material metadata and a pending status", %{conn: conn, material: material} do
    {:ok, view, _html} = live(conn, ~p"/materials/#{material.id}")

    assert has_element?(view, "#metadata")
    assert render(view) =~ "The Intelligent Investor"
    assert has_element?(view, "#material-status .badge", "pending")
    assert has_element?(view, "#chunk-count", "0 chunks")
  end

  test "clicking Update data enqueues an ingestion job and disables the button", %{
    conn: conn,
    material: material
  } do
    {:ok, view, _html} = live(conn, ~p"/materials/#{material.id}")

    view |> element("#reprocess-button") |> render_click()

    assert_enqueued(
      worker: Equuleus.Workers.MaterialIngest,
      args: %{"material_id" => material.id}
    )

    assert has_element?(view, "#reprocess-button[disabled]")
  end

  test "live-updates when the ingest worker broadcasts progress", %{
    conn: conn,
    material: material
  } do
    {:ok, view, _html} = live(conn, ~p"/materials/#{material.id}")

    Req.Test.stub(Equuleus.LLM.Backend.Ollama, fn conn ->
      Req.Test.json(conn, %{"embeddings" => [List.duplicate(0.1, 768)]})
    end)

    {:ok, _} = RAG.ingest_material(material, "Margin of safety is the central concept.")
    {:ok, _} = Materials.update_status(material, :ready)
    Materials.broadcast_sync(material.id, {:material_ingest, material.id, :done})

    assert has_element?(view, "#material-status .badge", "ready")
    assert has_element?(view, "#chunk-count", "1 chunks")
    assert render(view) =~ "Margin of safety"
  end

  test "deleting a material navigates back to the list", %{conn: conn, material: material} do
    {:ok, view, _html} = live(conn, ~p"/materials/#{material.id}")

    view |> element("#delete-material-button") |> render_click()

    assert_redirect(view, ~p"/materials")
    assert_raise Ecto.NoResultsError, fn -> Materials.get_material!(material.id) end
  end

  test "visiting a deleted material's page redirects to the list with a flash instead of crashing",
       %{conn: conn, material: material} do
    {:ok, _} = Materials.delete_material(material)

    assert {:error, {:live_redirect, %{to: "/materials"}}} =
             result = live(conn, ~p"/materials/#{material.id}")

    assert {:ok, _view, html} = follow_redirect(result, conn)
    assert html =~ "could not be found"
  end
end
