defmodule Legato.Repo.Migrations.ScopeThreadMessageClientIdsToAuthors do
  use Ecto.Migration

  # Client ids are generated per message, so scoping them to the author is
  # still collision-free in practice while making per-author replay explicit.
  def up do
    drop_if_exists unique_index(:thread_messages, [:thread_id, :client_id])

    create unique_index(:thread_messages, [:thread_id, :user_id, :client_id],
             where: "client_id is not null"
           )
  end

  def down do
    drop_if_exists unique_index(:thread_messages, [:thread_id, :user_id, :client_id])

    create unique_index(:thread_messages, [:thread_id, :client_id],
             where: "client_id is not null"
           )
  end
end
