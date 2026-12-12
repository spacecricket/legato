defmodule Legato.Chat.Schemas.Thread do
  @moduledoc "A conversation containing an ordered sequence of messages."

  use Legato.Schema
  import Ecto.Changeset

  alias Legato.Chat.Schemas.{ThreadMember, ThreadMessage, Workspace, Zap}

  @type t :: %__MODULE__{}

  schema "threads" do
    field :name, :string
    field :is_private, :boolean, default: false
    field :is_deleted, :boolean, default: false
    field :message_count, :integer, default: 0
    field :last_message_at, :utc_datetime
    field :inserted_by, :string
    field :updated_by, :string
    belongs_to :workspace, Workspace, type: :binary_id
    has_many :thread_members, ThreadMember
    has_many :unacked_zaps, Zap, where: [is_deleted: false, is_acked: false]
    has_one :latest_message, ThreadMessage

    timestamps(type: :utc_datetime)
  end

  @doc false
  def changeset(thread, attrs) do
    thread
    |> cast(attrs, [
      :workspace_id,
      :name,
      :is_private,
      :is_deleted,
      :message_count,
      :last_message_at,
      :inserted_by,
      :updated_by
    ])
    |> validate_required([:workspace_id, :name, :inserted_by, :updated_by])
    |> foreign_key_constraint(:workspace_id)
  end

  @doc false
  def update_on_message_changeset(thread, attrs) do
    thread
    |> cast(attrs, [:message_count, :last_message_at])
    |> validate_required([:message_count, :last_message_at])
  end
end
