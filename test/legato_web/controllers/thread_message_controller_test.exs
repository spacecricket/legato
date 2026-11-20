defmodule LegatoWeb.ThreadMessageControllerTest do
  use LegatoWeb.ConnCase, async: true

  import Legato.Fixtures

  alias Legato.Chat.Mentions
  alias Legato.Repo

  setup %{conn: conn} do
    workspace = workspace_fixture()

    author =
      user_fixture(workspace, %{first_name: "Alice", last_name: "Anderson", handle: "alice"})

    member = user_fixture(workspace, %{first_name: "Bob", last_name: "Brown", handle: "bob"})
    outsider = user_fixture(workspace, %{first_name: "Joe", last_name: "Smith", handle: "joe"})

    thread = thread_fixture(workspace, %{name: "Design"})
    thread_member_fixture(thread, author)
    thread_member_fixture(thread, member)

    conn =
      Plug.Test.init_test_session(conn, %{
        signed_in: true,
        workspace_id: workspace.id,
        user_id: author.id
      })

    Phoenix.PubSub.subscribe(Legato.PubSub, "user:#{author.id}")
    Phoenix.PubSub.subscribe(Legato.PubSub, "user:#{member.id}")
    Phoenix.PubSub.subscribe(Legato.PubSub, "user:#{outsider.id}")

    %{
      conn: conn,
      workspace: workspace,
      thread: thread,
      author: author,
      member: member,
      outsider: outsider
    }
  end

  describe "POST /api/workspaces/:workspace_id/threads/:thread_id/messages" do
    test "creates a message and returns it with camelCase keys", ctx do
      body =
        ctx.conn
        |> post(messages_path(ctx.workspace, ctx.thread), %{content: "hello **world**"})
        |> json_response(201)

      assert body["content"] == "hello **world**"
      assert body["sequenceNumber"] == 1
      assert body["kind"] == "user_message"
      assert body["contentFormatVersion"] == 2
      assert body["userId"] == ctx.author.id
      assert body["threadId"] == ctx.thread.id
    end

    test "invites mentioned users and places the invitation first", ctx do
      content = "look #{Mentions.to_token("Joe Smith", ctx.outsider.id)}"

      body =
        ctx.conn
        |> post(messages_path(ctx.workspace, ctx.thread), %{
          content: content,
          inviteUserIds: [ctx.outsider.id],
          clientId: "client-1"
        })
        |> json_response(201)

      assert body["sequenceNumber"] == 2

      thread = Repo.get!(Legato.Chat.Schemas.Thread, ctx.thread.id)
      assert thread.message_count == 2

      invite =
        Repo.get_by!(Legato.Chat.Schemas.ThreadMessage,
          thread_id: ctx.thread.id,
          kind: "thread_invite"
        )

      assert invite.sequence_number == 1
      # Stored snake_case; camelized on the way out by the JSON encoder.
      assert invite.metadata["invited_user_id"] == ctx.outsider.id
    end

    test "returns 200 with the original message when a client id is replayed", ctx do
      params = %{content: "once", clientId: "client-1"}

      first =
        ctx.conn
        |> post(messages_path(ctx.workspace, ctx.thread), params)
        |> json_response(201)

      second =
        ctx.conn
        |> post(messages_path(ctx.workspace, ctx.thread), params)
        |> json_response(200)

      assert second["id"] == first["id"]
      assert second["sequenceNumber"] == 1
    end

    test "broadcasts the message to members and the mention to the mentioned user", ctx do
      content = "hi #{Mentions.to_token("Joe Smith", ctx.outsider.id)}"

      ctx.conn
      |> post(messages_path(ctx.workspace, ctx.thread), %{
        content: content,
        inviteUserIds: [ctx.outsider.id]
      })
      |> json_response(201)

      # Both members see both the invite and the message.
      assert_receive %Phoenix.Socket.Broadcast{
        event: "thread-message",
        payload: %{"kind" => "thread_invite"}
      }

      assert_receive %Phoenix.Socket.Broadcast{
        event: "thread-message",
        payload: %{"kind" => "user_message"}
      }

      assert_receive %Phoenix.Socket.Broadcast{event: "latest-thread-message"}
      assert_receive %Phoenix.Socket.Broadcast{event: "thread"}

      # The invitee gets the membership plus the same message stream.
      assert_receive %Phoenix.Socket.Broadcast{event: "thread-member", payload: member}
      assert member["userId"] == ctx.outsider.id

      assert_receive %Phoenix.Socket.Broadcast{event: "thread-mention", payload: mention}
      assert mention["threadId"] == ctx.thread.id
      assert mention["sequenceNumber"] == 2
    end

    test "returns 403 when the author is not a thread member", ctx do
      conn =
        Plug.Test.init_test_session(ctx.conn, %{
          signed_in: true,
          workspace_id: ctx.workspace.id,
          user_id: ctx.outsider.id
        })

      body =
        conn
        |> post(messages_path(ctx.workspace, ctx.thread), %{content: "nope"})
        |> json_response(403)

      assert body["error"] == "Not a member of this thread"
    end

    test "returns 404 for an unknown thread", ctx do
      body =
        ctx.conn
        |> post(messages_path(ctx.workspace, %{id: Ecto.UUID.generate()}), %{content: "hi"})
        |> json_response(404)

      assert body["error"] == "Thread not found"
    end

    test "returns 422 when an invited user was not mentioned", ctx do
      body =
        ctx.conn
        |> post(messages_path(ctx.workspace, ctx.thread), %{
          content: "no mention",
          inviteUserIds: [ctx.outsider.id]
        })
        |> json_response(422)

      assert body["error"] == "Invited users must be mentioned in the content"
    end

    test "returns 422 for blank content", ctx do
      body =
        ctx.conn
        |> post(messages_path(ctx.workspace, ctx.thread), %{content: "  "})
        |> json_response(422)

      assert body["error"] == "Content can't be blank"
    end

    test "returns 401 when not signed in", ctx do
      conn = Plug.Test.init_test_session(ctx.conn, %{signed_in: false})

      body =
        conn
        |> post(messages_path(ctx.workspace, ctx.thread), %{content: "hi"})
        |> json_response(401)

      assert body["error"] == "Not signed in"
    end

    test "returns 400 when the workspace does not match the session", ctx do
      other_workspace = workspace_fixture(%{slug: "other", name: "Other"})

      body =
        ctx.conn
        |> post(messages_path(other_workspace, ctx.thread), %{content: "hi"})
        |> json_response(400)

      assert body["error"] == "No workspace in session or slug mismatch"
    end
  end

  defp messages_path(workspace, thread) do
    "/api/workspaces/#{workspace.id}/threads/#{thread.id}/messages"
  end
end
