defmodule Legato.Repo.Migrations.CreateThreadMessageMentions do
  use Ecto.Migration

  def change do
    create table(:thread_message_mentions) do
      # member: mentioned user was already in the thread
      # invited: mentioned user was added to the thread by this message
      # declined: mentioned user is not in the thread and was not invited
      add :status, :string, null: false
      add :inserted_by, :string
      add :updated_by, :string
      add :workspace_id, references(:workspaces), null: false
      add :thread_id, references(:threads), null: false
      add :thread_message_id, references(:thread_messages), null: false
      add :mentioned_user_id, references(:users), null: false

      timestamps(type: :utc_datetime)
    end

    create constraint(:thread_message_mentions, :thread_message_mentions_status_check,
             check: "status in ('member', 'invited', 'declined')"
           )

    create unique_index(
             :thread_message_mentions,
             [:thread_message_id, :mentioned_user_id]
           )

    # Drives the passive "mentioned you" marker: unread mentions for a user.
    create index(:thread_message_mentions, [:mentioned_user_id, :status])
    create index(:thread_message_mentions, [:thread_id, :mentioned_user_id])
    create index(:thread_message_mentions, [:workspace_id])
  end
end
