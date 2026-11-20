defmodule LegatoWeb.ThreadMessageController do
  use LegatoWeb, :controller
  require Logger
  import Ecto.Query
  alias Legato.Repo
  alias Legato.Chat.Chat
  alias Legato.Chat.Schemas.{ThreadMessage}
  alias LegatoWeb.ChatBroadcast

  def get_messages(
        conn,
        %{"workspace_id" => workspace_id, "thread_id" => thread_id}
      )
      when is_binary(workspace_id) and is_binary(thread_id) do
    with true <- get_session(conn, :signed_in),
         ^workspace_id <- get_session(conn, :workspace_id) do
      query =
        from tm in ThreadMessage,
          where: tm.thread_id == ^thread_id

      render(conn, :index, messages: Repo.all(query))
    else
      false ->
        conn
        |> put_status(:unauthorized)
        |> json(%{error: "Not signed in"})

      nil ->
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
        client_id: Map.get(params, "client_id"),
        invite_user_ids: Map.get(params, "invite_user_ids", [])
      }

      case Chat.post_thread_message(workspace_id, thread_id, user_id, attrs) do
        {:ok, result} ->
          # Broadcast after the transaction has committed, never inside it.
          ChatBroadcast.message_posted(result)

          conn
          |> put_status(if(result.replayed?, do: :ok, else: :created))
          |> render(:show, message: result.message)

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
end
