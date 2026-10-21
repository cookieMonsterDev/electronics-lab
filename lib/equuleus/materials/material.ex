defmodule Equuleus.Materials.Material do
  @moduledoc """
  A tracked learning material — a book/article/note upload or a URL — the
  second source (alongside filings) feeding the RAG knowledge base. See
  `Equuleus.Materials` and `Equuleus.RAG.ingest_material/3`.
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias Equuleus.Scraper

  schema "materials" do
    field :kind, Ecto.Enum, values: [:book, :article, :url, :note]
    field :title, :string
    field :author, :string
    field :source_url, :string
    field :file_path, :string
    field :status, Ecto.Enum, values: [:pending, :processing, :ready, :error], default: :pending
    field :processing_error, :string

    timestamps()
  end

  @doc false
  def changeset(material, attrs) do
    material
    |> cast(attrs, [
      :kind,
      :title,
      :author,
      :source_url,
      :file_path,
      :status,
      :processing_error
    ])
    |> validate_required([:kind, :title])
    |> validate_change(:source_url, &validate_http_url/2)
  end

  # The same outbound guard `Equuleus.Scraper.fetch/2` applies, so a URL the
  # ingest worker would refuse is rejected up front.
  defp validate_http_url(field, url) do
    case Scraper.validate_url(url) do
      {:ok, _uri} -> []
      {:error, {:blocked_url, _reason}} -> [{field, "must be a public http(s) URL"}]
    end
  end
end
