defmodule Equuleus.Workers.MaterialIngest do
  @moduledoc """
  Extracts text from a material's upload or URL (`Equuleus.Materials.TextExtractor`
  / `Equuleus.Scraper`), then chunks/embeds it into the knowledge base via
  `Equuleus.RAG.ingest_material/3`. Broadcasts progress over
  `Equuleus.Materials.sync_topic/1` so `MaterialLive` can show live status,
  mirroring `Equuleus.Workers.CompanySync`.
  """

  use Oban.Worker,
    queue: :ingest,
    max_attempts: 3,
    unique: [period: 600, fields: [:args], keys: [:material_id], states: :incomplete]

  alias Equuleus.Materials
  alias Equuleus.Materials.TextExtractor
  alias Equuleus.RAG
  alias Equuleus.Scraper

  @impl true
  def perform(%Oban.Job{args: %{"material_id" => material_id}}) do
    material = Materials.get_material!(material_id)

    with {:ok, material} <- Materials.update_status(material, :processing),
         {:ok, text} <- extract_text(material),
         {:ok, _} <- RAG.ingest_material(material, text),
         {:ok, _material} <- Materials.update_status(material, :ready) do
      Materials.broadcast_sync(material.id, {:material_ingest, material.id, :done})
      :ok
    else
      {:error, :no_source} = error ->
        Materials.update_status(material, :error, inspect(:no_source))
        Materials.broadcast_sync(material.id, {:material_ingest, material.id, error})
        # A material with neither a source URL nor a file path will never
        # gain one between attempts — retrying just burns all 3 tries.
        {:cancel, :no_source}

      {:error, reason} ->
        Materials.update_status(material, :error, inspect(reason))
        Materials.broadcast_sync(material.id, {:material_ingest, material.id, {:error, reason}})
        {:error, reason}
    end
  end

  defp extract_text(%{kind: :url, source_url: url}) when is_binary(url),
    do: Scraper.fetch_article(url)

  defp extract_text(%{file_path: file_path}) when is_binary(file_path),
    do: TextExtractor.extract(Materials.absolute_path(file_path))

  defp extract_text(_material), do: {:error, :no_source}
end
