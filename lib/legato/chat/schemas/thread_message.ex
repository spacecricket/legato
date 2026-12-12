defmodule Legato.Chat.Schemas.ThreadMessage do
  @moduledoc "A message or system event in a thread."

  use Legato.Schema
  import Ecto.Changeset

  alias Legato.Chat.Kinds
  alias Legato.Chat.Schemas.{Thread, ThreadMessageMention, User, Workspace}

  @type t :: %__MODULE__{}

  schema "thread_messages" do
    field :sequence_number, :integer
    field :version, :integer, default: 1
    field :content, :string
    field :content_format_version, :integer
    field :kind, :string, default: Kinds.user_message()
    field :metadata, :map, default: %{}
    field :idempotency_key, :string
    field :is_deleted, :boolean, default: false
    field :inserted_by, :string
    field :updated_by, :string
    belongs_to :workspace, Workspace, type: :binary_id
    belongs_to :thread, Thread, type: :binary_id
    belongs_to :user, User, type: :binary_id
    has_many :mentions, ThreadMessageMention

    timestamps(type: :utc_datetime)
  end

  @doc false
  def changeset(thread_message, attrs) do
    thread_message
    |> cast(attrs, [
      :workspace_id,
      :thread_id,
      :user_id,
      :sequence_number,
      :version,
      :content,
      :content_format_version,
      :kind,
      :metadata,
      :idempotency_key,
      :is_deleted,
      :inserted_by,
      :updated_by
    ])
    |> validate_required([
      :workspace_id,
      :thread_id,
      :user_id,
      :sequence_number,
      :content,
      :content_format_version,
      :kind,
      :inserted_by,
      :updated_by
    ])
    |> validate_inclusion(:kind, Kinds.message_kinds())
    |> validate_length(:idempotency_key, max: 255)
    |> unique_constraint([:thread_id, :sequence_number])
    |> unique_constraint([:thread_id, :user_id, :idempotency_key])
    |> foreign_key_constraint(:workspace_id)
    |> foreign_key_constraint(:thread_id)
    |> foreign_key_constraint(:user_id)
  end
end
