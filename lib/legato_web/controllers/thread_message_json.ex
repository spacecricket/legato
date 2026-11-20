defmodule LegatoWeb.ThreadMessageJSON do
  alias Legato.Chat.Schemas.{ThreadMessage}

  @doc """
  Renders a single thread message.
  """
  def show(%{message: message}) do
    thread_message(message)
  end

  @doc """
  Renders a list of thread messages.
  """
  def index(%{messages: messages}) do
    for %ThreadMessage{} = message <- messages do
      thread_message(message)
    end
  end

  defp thread_message(%ThreadMessage{} = message) do
    %{
      id: message.id,
      workspace_id: message.workspace_id,
      thread_id: message.thread_id,
      user_id: message.user_id,
      sequence_number: message.sequence_number,
      version: message.version,
      content: message.content,
      content_format_version: message.content_format_version,
      kind: message.kind,
      metadata: message.metadata,
      is_deleted: message.is_deleted,
      inserted_by: message.inserted_by,
      updated_by: message.updated_by,
      inserted_at: message.inserted_at,
      updated_at: message.updated_at
    }
  end
end
