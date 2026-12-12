defmodule Legato.Chat.Schemas.ThreadMessageMention do
  @moduledoc "A user mentioned by a thread message, with their invite status."

  use Legato.Schema
  import Ecto.Changeset

  alias Legato.Chat.Kinds
  alias Legato.Chat.Schemas.{Thread, ThreadMessage, User, Workspace}

  @type t :: %__MODULE__{}

  schema "thread_message_mentions" do
    field :status, :string
    field :inserted_by, :string
    field :updated_by, :string
    belongs_to :workspace, Workspace, type: :binary_id
    belongs_to :thread, Thread, type: :binary_id
    belongs_to :thread_message, ThreadMessage, type: :binary_id
    belongs_to :mentioned_user, User, type: :binary_id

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
    |> validate_inclusion(:status, Kinds.mention_statuses())
    |> unique_constraint([:thread_message_id, :mentioned_user_id])
    |> foreign_key_constraint(:workspace_id)
    |> foreign_key_constraint(:thread_id)
    |> foreign_key_constraint(:thread_message_id)
    |> foreign_key_constraint(:mentioned_user_id)
  end
end
