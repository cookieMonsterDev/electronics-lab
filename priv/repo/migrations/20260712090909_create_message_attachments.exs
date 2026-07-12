defmodule Equuleus.Repo.Migrations.CreateMessageAttachments do
  use Ecto.Migration

  def change do
    create table(:message_attachments) do
      add :message_id, references(:messages, on_delete: :delete_all), null: false
      add :document_id, references(:documents, on_delete: :delete_all), null: false
      add :filename, :string, null: false
      add :mime_type, :string

      timestamps()
    end

    create index(:message_attachments, [:message_id])
    create index(:message_attachments, [:document_id])
  end
end
