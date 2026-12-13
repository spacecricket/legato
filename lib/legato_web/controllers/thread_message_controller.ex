defmodule LegatoWeb.ThreadMessageController do
  use LegatoWeb, :controller
  require Logger
  import Ecto.Query
  alias Legato.Repo
  alias Legato.Chat.Chat
  alias Legato.Chat.Schemas.{Thread, ThreadMember, ThreadMessage}
  alias LegatoWeb.ChatBroadcast

  @default_limit 100
  @max_limit 100

  # Members resume this many messages before their read watermark so they see
  # the conversation leading up to what they last read.
  @context_messages 20

  def get_messages(
        conn,
        %{"workspace_id" => workspace_id, "thread_id" => thread_id} = params
      )
      when is_binary(workspace_id) and is_binary(thread_id) do
    with true <- get_session(conn, :signed_in),
         ^workspace_id <- get_session(conn, :workspace_id),
         user_id when is_binary(user_id) <- get_session(conn, :user_id),
         {:ok, thread} <- fetch_thread(workspace_id, thread_id),
         {:ok, member} <- authorize_thread_read(thread, user_id),
         {:ok, limit} <- fetch_limit(params),
         {:ok, window} <- fetch_window(params) do
      render(conn, :index, list_messages(thread, member, window, limit))
    else
      false ->
        conn
        |> put_status(:unauthorized)
        |> json(%{error: "Not signed in"})

      {:error, :thread_not_found} ->
        conn
        |> put_status(:not_found)
        |> json(%{error: "Thread not found"})

      {:error, :forbidden} ->
        conn
        |> put_status(:forbidden)
        |> json(%{error: "Not a member of this thread"})

      {:error, :invalid_limit} ->
        conn
        |> put_status(:bad_request)
        |> json(%{error: "Invalid limit"})

      {:error, :invalid_cursor} ->
        conn
        |> put_status(:bad_request)
        |> json(%{error: "Invalid cursor"})

      _ ->
        conn
        |> put_status(:bad_request)
        |> json(%{error: "No workspace in session or slug mismatch"})
    end
  end

  def post_message(
        conn,
        %{"workspace_id" => workspace_id, "thread_id" => thread_id} = params
      )
      when is_binary(workspace_id) and is_binary(thread_id) do
    with true <- get_session(conn, :signed_in),
         ^workspace_id <- get_session(conn, :workspace_id),
         user_id when is_binary(user_id) <- get_session(conn, :user_id) do
      attrs = %{
        content: Map.get(params, "content", ""),
        idempotency_key: Map.get(params, "idempotency_key"),
        invite_user_ids: Map.get(params, "invite_user_ids", [])
      }

      case Chat.post_thread_message(workspace_id, thread_id, user_id, attrs) do
        {:ok, result} ->
          # The message is already committed, so a failed broadcast must not
          # turn this into an error response: the client would retry, hit the
          # replay path, and the event would never be sent.
          broadcast(result)

          conn
          |> put_status(if(result.replayed?, do: :ok, else: :created))
          |> render(:create, message: result.message, messages: result.messages)

        {:error, :thread_not_found} ->
          conn
          |> put_status(:not_found)
          |> json(%{error: "Thread not found"})

        {:error, :author_not_found} ->
          conn
          |> put_status(:not_found)
          |> json(%{error: "User not found"})

        {:error, :not_a_member} ->
          conn
          |> put_status(:forbidden)
          |> json(%{error: "Not a member of this thread"})

        {:error, :invalid_content} ->
          conn
          |> put_status(:unprocessable_entity)
          |> json(%{error: "Content can't be blank"})

        {:error, :invalid_idempotency_key} ->
          conn
          |> put_status(:unprocessable_entity)
          |> json(%{error: "Invalid idempotency key"})

        {:error, :invalid_invite_user_ids} ->
          conn
          |> put_status(:unprocessable_entity)
          |> json(%{error: "Invalid invite user ids"})

        {:error, {:unknown_mentions, user_ids}} ->
          conn
          |> put_status(:unprocessable_entity)
          |> json(%{error: "Unknown mentioned users", user_ids: user_ids})

        {:error, {:invalid_invites, user_ids}} ->
          conn
          |> put_status(:unprocessable_entity)
          |> json(%{error: "Invited users must be mentioned in the content", user_ids: user_ids})
      end
    else
      false ->
        conn
        |> put_status(:unauthorized)
        |> json(%{error: "Not signed in"})

      _ ->
        conn
        |> put_status(:bad_request)
        |> json(%{error: "No workspace in session or slug mismatch"})
    end
  end

  # Public threads are readable by anyone in the workspace; private threads are
  # readable only by their active members. The membership, when there is one,
  # carries the read watermark that anchors the first page.
  defp authorize_thread_read(%Thread{is_private: false} = thread, user_id) do
    {:ok, fetch_member(thread, user_id)}
  end

  defp authorize_thread_read(%Thread{} = thread, user_id) do
    case fetch_member(thread, user_id) do
      %ThreadMember{} = member -> {:ok, member}
      nil -> {:error, :forbidden}
    end
  end

  defp fetch_member(%Thread{id: thread_id}, user_id) do
    Repo.get_by(ThreadMember, thread_id: thread_id, user_id: user_id, is_deleted: false)
  end

  defp fetch_thread(workspace_id, thread_id) do
    case Repo.get_by(Thread, id: thread_id, workspace_id: workspace_id, is_deleted: false) do
      %Thread{} = thread -> {:ok, thread}
      nil -> {:error, :thread_not_found}
    end
  end

  # No cursor returns the anchored first page; `before` and `after` page away
  # from the sequence numbers the client already holds.
  defp list_messages(%Thread{} = thread, member, window, limit) do
    messages =
      case window do
        :initial ->
          start = initial_start(thread, member, limit)

          from(tm in ThreadMessage,
            where: tm.thread_id == ^thread.id and tm.sequence_number >= ^start,
            order_by: tm.sequence_number,
            limit: ^limit
          )
          |> Repo.all()

        {:before, sequence_number} ->
          from(tm in ThreadMessage,
            where: tm.thread_id == ^thread.id and tm.sequence_number < ^sequence_number,
            order_by: [desc: tm.sequence_number],
            limit: ^limit
          )
          |> Repo.all()
          |> Enum.reverse()

        {:after, sequence_number} ->
          from(tm in ThreadMessage,
            where: tm.thread_id == ^thread.id and tm.sequence_number > ^sequence_number,
            order_by: tm.sequence_number,
            limit: ^limit
          )
          |> Repo.all()
      end

    message_page(thread.id, messages, member)
  end

  # Members resume twenty messages before their read watermark for context.
  # Readers without a watermark (public threads, never-read threads) get the
  # tail of the thread instead of its first page.
  defp initial_start(%Thread{} = thread, member, limit) do
    case member && member.watermark do
      watermark when is_integer(watermark) and watermark > 0 ->
        max(1, watermark - @context_messages)

      _ ->
        max(1, thread.message_count - limit + 1)
    end
  end

  defp message_page(thread_id, messages, member) do
    oldest = List.first(messages)
    newest = List.last(messages)

    %{
      messages: messages,
      last_read_sequence_number: read_watermark(member),
      oldest_sequence_number: oldest && oldest.sequence_number,
      newest_sequence_number: newest && newest.sequence_number,
      has_more_before: oldest != nil and exists_before?(thread_id, oldest.sequence_number),
      has_more_after: newest != nil and exists_after?(thread_id, newest.sequence_number)
    }
  end

  defp read_watermark(%ThreadMember{watermark: watermark}) when watermark > 0, do: watermark
  defp read_watermark(_member), do: nil

  defp exists_before?(thread_id, sequence_number) do
    Repo.exists?(
      from(tm in ThreadMessage,
        where: tm.thread_id == ^thread_id and tm.sequence_number < ^sequence_number
      )
    )
  end

  defp exists_after?(thread_id, sequence_number) do
    Repo.exists?(
      from(tm in ThreadMessage,
        where: tm.thread_id == ^thread_id and tm.sequence_number > ^sequence_number
      )
    )
  end

  defp fetch_limit(%{"limit" => limit}) when is_integer(limit) and limit > 0 do
    {:ok, min(limit, @max_limit)}
  end

  defp fetch_limit(%{"limit" => limit}) when is_binary(limit) do
    case Integer.parse(limit) do
      {limit, ""} when limit > 0 -> {:ok, min(limit, @max_limit)}
      _ -> {:error, :invalid_limit}
    end
  end

  defp fetch_limit(_params), do: {:ok, @default_limit}

  defp fetch_window(params) do
    case {Map.get(params, "before"), Map.get(params, "after")} do
      {nil, nil} -> {:ok, :initial}
      {before, nil} -> parse_cursor(before, :before)
      {nil, after_sequence} -> parse_cursor(after_sequence, :after)
      {_before, _after} -> {:error, :invalid_cursor}
    end
  end

  defp parse_cursor(cursor, direction) when is_binary(cursor) and cursor != "" do
    case Integer.parse(cursor) do
      {sequence_number, ""} when sequence_number > 0 -> {:ok, {direction, sequence_number}}
      _ -> {:error, :invalid_cursor}
    end
  end

  defp parse_cursor(_cursor, _direction), do: {:error, :invalid_cursor}

  defp broadcast(result) do
    ChatBroadcast.message_posted(result)
  rescue
    error ->
      Logger.error(
        "failed to broadcast thread message: " <> Exception.format(:error, error, __STACKTRACE__)
      )
  catch
    kind, reason ->
      Logger.error(
        "failed to broadcast thread message: " <> Exception.format(kind, reason, __STACKTRACE__)
      )
  end
end
