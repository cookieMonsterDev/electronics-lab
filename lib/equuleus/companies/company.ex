defmodule Equuleus.Companies.Company do
  use Ecto.Schema
  import Ecto.Changeset

  @statuses ~w(active archived)
  @sync_states ~w(idle queued running error)

  schema "companies" do
    field :cik, :string
    field :ticker, :string
    field :name, :string
    field :exchange, :string
    field :sic, :string
    field :sic_description, :string
    field :fiscal_year_end, :string
    field :website, :string
    field :state_of_incorporation, :string
    field :source, :string, default: "edgar"
    field :status, :string, default: "active"
    field :last_synced_at, :utc_datetime
    field :sync_state, :string, default: "idle"
    field :sync_error, :string

    timestamps()
  end

  @doc false
  def changeset(company, attrs) do
    company
    |> cast(attrs, [
      :cik,
      :ticker,
      :name,
      :exchange,
      :sic,
      :sic_description,
      :fiscal_year_end,
      :website,
      :state_of_incorporation,
      :source,
      :status,
      :sync_state,
      :sync_error,
      :last_synced_at
    ])
    |> update_change(:cik, fn cik -> cik && Equuleus.Edgar.pad_cik(cik) end)
    |> validate_required([:cik, :name])
    |> validate_inclusion(:status, @statuses)
    |> validate_inclusion(:sync_state, @sync_states)
    |> validate_inclusion(:source, Equuleus.DataSources.source_names())
    |> unique_constraint(:cik)
  end
end
