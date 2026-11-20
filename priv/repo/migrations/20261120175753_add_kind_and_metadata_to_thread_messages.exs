defmodule Legato.Repo.Migrations.AddKindAndMetadataToThreadMessages do
  use Ecto.Migration

  def change do
    alter table(:thread_messages) do
      add :kind, :string, null: false, default: "user_message"
      add :metadata, :map, null: false, default: %{}
      add :client_id, :string
    end

    create constraint(:thread_messages, :thread_messages_kind_check,
             check: "kind in ('user_message', 'thread_invite', 'thread_member_added')"
           )

    # Lets clients retry a failed send without allocating a second sequence
    # number. Scoped to the thread because client ids are generated per message.
    create unique_index(:thread_messages, [:thread_id, :client_id],
             where: "client_id is not null"
           )

    create index(:thread_messages, [:thread_id, :kind])
  end
end
