defmodule Equuleus.Workers.MaterialIngestTest do
  use Equuleus.DataCase, async: false

  alias Equuleus.Materials
  alias Equuleus.RAG
  alias Equuleus.Workers.MaterialIngest

  setup do
    Req.Test.stub(Equuleus.LLM.Backend.Ollama, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      %{"input" => input} = Jason.decode!(body)

      Req.Test.json(conn, %{"embeddings" => Enum.map(input, fn _ -> List.duplicate(0.1, 768) end)})
    end)

    :ok
  end

  test "perform/1 extracts and ingests an uploaded file, marking the material ready" do
    path = Path.join(System.tmp_dir!(), "material-#{System.unique_integer([:positive])}.txt")
    File.write!(path, "Uploaded file contents.")

    {:ok, material} =
      Materials.create_material(%{kind: :note, title: "A note", file_path: path})

    Materials.subscribe_to_sync(material.id)

    assert :ok = perform_job(MaterialIngest, %{"material_id" => material.id})

    updated = Materials.get_material!(material.id)
    assert updated.status == :ready
    assert RAG.material_document(material.id)

    assert_received {:material_ingest, _id, :done}
  end

  test "perform/1 fetches and ingests a URL via the scraper" do
    Req.Test.stub(Equuleus.Scraper, fn conn ->
      if String.ends_with?(conn.request_path, "robots.txt") do
        Plug.Conn.send_resp(conn, 404, "not found")
      else
        conn
        |> Plug.Conn.put_resp_content_type("text/html")
        |> Plug.Conn.send_resp(200, "<html><body><p>Article text.</p></body></html>")
      end
    end)

    {:ok, material} =
      Materials.create_material(%{
        kind: :url,
        title: "An article",
        source_url: "https://example.com/a"
      })

    assert :ok = perform_job(MaterialIngest, %{"material_id" => material.id})

    updated = Materials.get_material!(material.id)
    assert updated.status == :ready

    document = RAG.material_document(material.id)
    assert document
    assert Enum.any?(document.chunks, &(&1.text =~ "Article text."))
  end

  test "perform/1 marks the material as errored when extraction fails" do
    path = Path.join(System.tmp_dir!(), "material-#{System.unique_integer([:positive])}.pdf")
    File.write!(path, "irrelevant")

    {:ok, material} =
      Materials.create_material(%{kind: :book, title: "A PDF", file_path: path})

    Materials.subscribe_to_sync(material.id)

    assert {:error, _reason} = perform_job(MaterialIngest, %{"material_id" => material.id})

    updated = Materials.get_material!(material.id)
    assert updated.status == :error
    assert updated.processing_error != nil

    assert_received {:material_ingest, _id, {:error, _reason}}
  end

  test "perform/1 cancels instead of retrying when the material has neither a file nor a URL" do
    {:ok, material} = Materials.create_material(%{kind: :note, title: "Sourceless note"})

    assert {:cancel, :no_source} = perform_job(MaterialIngest, %{"material_id" => material.id})

    updated = Materials.get_material!(material.id)
    assert updated.status == :error
  end

  test "perform/1 marks the material as errored instead of leaving it processing when ingestion raises" do
    Req.Test.stub(Equuleus.Scraper, fn _conn -> raise "scraper exploded" end)

    {:ok, material} =
      Materials.create_material(%{
        kind: :url,
        title: "An article",
        source_url: "https://example.com/a"
      })

    Materials.subscribe_to_sync(material.id)

    assert {:error, {:exception, %RuntimeError{}}} =
             perform_job(MaterialIngest, %{"material_id" => material.id})

    updated = Materials.get_material!(material.id)
    assert updated.status == :error
    assert updated.processing_error =~ "scraper exploded"
    assert_received {:material_ingest, _id, {:error, "scraper exploded"}}
  end

  test "perform/1 errors a legacy row whose source_url has no scheme" do
    {:ok, material} =
      Materials.create_material(%{kind: :url, title: "Legacy", source_url: "https://example.com"})

    Repo.update_all(from(m in Materials.Material, where: m.id == ^material.id),
      set: [source_url: "example.com/a"]
    )

    assert {:error, _reason} = perform_job(MaterialIngest, %{"material_id" => material.id})
    assert Materials.get_material!(material.id).status == :error
  end

  test "perform/1 cancels when the material was deleted" do
    assert {:cancel, :material_not_found} = perform_job(MaterialIngest, %{"material_id" => -1})
  end

  test "enqueuing the same material_id twice while a job is incomplete only creates one job" do
    {:ok, material} = Materials.create_material(%{kind: :note, title: "A note"})

    assert {:ok, job1} = Oban.insert(MaterialIngest.new(%{"material_id" => material.id}))
    assert {:ok, job2} = Oban.insert(MaterialIngest.new(%{"material_id" => material.id}))

    assert job1.id == job2.id
  end
end
