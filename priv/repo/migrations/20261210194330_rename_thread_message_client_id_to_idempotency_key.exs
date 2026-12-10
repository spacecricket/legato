defmodule Legato.Repo.Migrations.RenameThreadMessageClientIdToIdempotencyKey do
  use Ecto.Migration

  def up do
    drop_if_exists unique_index(:thread_messages, [:thread_id, :user_id, :client_id])

    rename table(:thread_messages), :client_id, to: :idempotency_key

    create unique_index(:thread_messages, [:thread_id, :user_id, :idempotency_key],
             where: "idempotency_key is not null"
           )
  end

  def down do
    drop_if_exists unique_index(:thread_messages, [:thread_id, :user_id, :idempotency_key])

    rename table(:thread_messages), :idempotency_key, to: :client_id

    create unique_index(:thread_messages, [:thread_id, :user_id, :client_id],
             where: "client_id is not null"
           )
  end
end
