defmodule LegatoWeb.ThreadMessageController do
  use LegatoWeb, :controller
  require Logger
  import Ecto.Query
  alias Legato.Repo
  alias Legato.Chat.Chat
  alias Legato.Chat.Schemas.{Thread, ThreadMember, ThreadMessage}
  alias LegatoWeb.ChatBroadcast

  def get_messages(
        conn,
        %{"workspace_id" => workspace_id, "thread_id" => thread_id}
      )
      when is_binary(workspace_id) and is_binary(thread_id) do
    with true <- get_session(conn, :signed_in),
         ^workspace_id <- get_session(conn, :workspace_id),
         user_id when is_binary(user_id) <- get_session(conn, :user_id),
         {:ok, thread} <- fetch_thread(workspace_id, thread_id),
         :ok <- authorize_thread_read(thread, user_id) do
      query =
        from tm in ThreadMessage,
          where: tm.thread_id == ^thread_id,
          order_by: tm.sequence_number

      render(conn, :index, messages: Repo.all(query))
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
  # readable only by their active members.
  defp authorize_thread_read(%Thread{is_private: false}, _user_id), do: :ok

  defp authorize_thread_read(%Thread{id: thread_id}, user_id) do
    query =
      from tm in ThreadMember,
        where: tm.thread_id == ^thread_id and tm.user_id == ^user_id and not tm.is_deleted

    if Repo.exists?(query), do: :ok, else: {:error, :forbidden}
  end

  defp fetch_thread(workspace_id, thread_id) do
    case Repo.get_by(Thread, id: thread_id, workspace_id: workspace_id, is_deleted: false) do
      %Thread{} = thread -> {:ok, thread}
      nil -> {:error, :thread_not_found}
    end
  end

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
