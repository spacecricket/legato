defmodule Legato.Chat.Schemas.ThreadMessageMention do
  use Legato.Schema
  import Ecto.Changeset

  @statuses ~w(member invited not_invited)

  schema "thread_message_mentions" do
    field :status, :string
    field :inserted_by, :string
    field :updated_by, :string
    belongs_to :workspace, Legato.Chat.Schemas.Workspace, type: :binary_id
    belongs_to :thread, Legato.Chat.Schemas.Thread, type: :binary_id
    belongs_to :thread_message, Legato.Chat.Schemas.ThreadMessage, type: :binary_id
    belongs_to :mentioned_user, Legato.Chat.Schemas.User, type: :binary_id

    timestamps(type: :utc_datetime)
  end

  @doc false
  def changeset(thread_message_mention, attrs) do
    thread_message_mention
    |> cast(attrs, [
      :workspace_id,
      :thread_id,
      :thread_message_id,
      :mentioned_user_id,
      :status,
      :inserted_by,
      :updated_by
    ])
    |> validate_required([
      :workspace_id,
      :thread_id,
      :thread_message_id,
      :mentioned_user_id,
      :status,
      :inserted_by,
      :updated_by
    ])
    |> validate_inclusion(:status, @statuses)
    |> unique_constraint([:thread_message_id, :mentioned_user_id])
    |> foreign_key_constraint(:workspace_id)
    |> foreign_key_constraint(:thread_id)
    |> foreign_key_constraint(:thread_message_id)
    |> foreign_key_constraint(:mentioned_user_id)
  end
end
