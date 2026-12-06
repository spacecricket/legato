defmodule Legato.Repo.Migrations.RenameDeclinedMentionStatusToNotInvited do
  use Ecto.Migration

  def up do
    execute "UPDATE thread_message_mentions SET status = 'not_invited' WHERE status = 'declined'"

    drop constraint(:thread_message_mentions, :thread_message_mentions_status_check)

    create constraint(:thread_message_mentions, :thread_message_mentions_status_check,
             check: "status in ('member', 'invited', 'not_invited')"
           )
  end

  def down do
    drop constraint(:thread_message_mentions, :thread_message_mentions_status_check)

    create constraint(:thread_message_mentions, :thread_message_mentions_status_check,
             check: "status in ('member', 'invited', 'declined')"
           )

    execute "UPDATE thread_message_mentions SET status = 'declined' WHERE status = 'not_invited'"
  end
end
