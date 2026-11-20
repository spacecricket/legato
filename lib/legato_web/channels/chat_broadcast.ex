defmodule LegatoWeb.ChatBroadcast do
  @moduledoc """
  Publishes thread activity to each affected user's `user:<id>` topic.

  Channel payloads bypass the endpoint's camelCase JSON encoder, so they are
  camelized explicitly here to match the REST payloads the SPA already parses.
  Callers must invoke this after the write transaction commits, never inside it.
  """

  alias Legato.Chat.Schemas.{Thread, ThreadMember, ThreadMessage}
  alias LegatoWeb.{Endpoint, ThreadMessageJSON}

  def message_posted(%{replayed?: true}), do: :ok

  def message_posted(%{} = result) do
    thread_payload = thread_payload(result.thread)
    message_payloads = Enum.map(result.messages, &message_payload/1)
    latest_payload = List.last(message_payloads)
    mention = mention_payload(result.thread, List.last(result.messages))

    Enum.each(result.member_ids, fn user_id ->
      topic = topic(user_id)
      Enum.each(message_payloads, &Endpoint.broadcast(topic, "thread-message", &1))
      Endpoint.broadcast(topic, "latest-thread-message", latest_payload)
      Endpoint.broadcast(topic, "thread", thread_payload)
    end)

    Enum.each(result.invited_members, fn member ->
      Endpoint.broadcast(topic(member.user_id), "thread-member", member_payload(member))
    end)

    # Mention identity must not ride on the shared message payload, so only the
    # mentioned users receive this event.
    Enum.each(result.mentioned_user_ids, fn user_id ->
      Endpoint.broadcast(topic(user_id), "thread-mention", mention)
    end)

    :ok
  end

  defp topic(user_id), do: "user:#{user_id}"

  defp thread_payload(%Thread{} = thread) do
    %{
      id: thread.id,
      workspace_id: thread.workspace_id,
      name: thread.name,
      is_private: thread.is_private,
      is_deleted: thread.is_deleted,
      message_count: thread.message_count,
      last_message_at: thread.last_message_at,
      inserted_by: thread.inserted_by,
      updated_by: thread.updated_by,
      inserted_at: thread.inserted_at,
      updated_at: thread.updated_at
    }
    |> ProperCase.to_camel_case()
  end

  defp message_payload(%ThreadMessage{} = message) do
    ThreadMessageJSON.show(%{message: message})
    |> ProperCase.to_camel_case()
  end

  defp member_payload(%ThreadMember{} = member) do
    %{
      id: member.id,
      workspace_id: member.workspace_id,
      thread_id: member.thread_id,
      user_id: member.user_id,
      watermark: member.watermark,
      watermark_updated_at: member.watermark_updated_at,
      is_deleted: member.is_deleted,
      inserted_by: member.inserted_by,
      updated_by: member.updated_by,
      inserted_at: member.inserted_at,
      updated_at: member.updated_at
    }
    |> ProperCase.to_camel_case()
  end

  defp mention_payload(%Thread{} = thread, %ThreadMessage{} = message) do
    %{
      thread_id: thread.id,
      thread_message_id: message.id,
      sequence_number: message.sequence_number
    }
    |> ProperCase.to_camel_case()
  end
end
