defmodule LegatoWeb.ThreadMessageControllerTest do
  use LegatoWeb.ConnCase, async: true

  import Legato.Fixtures

  alias Legato.Chat.Mentions
  alias Legato.Chat.Schemas.ThreadMember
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
        |> post(messages_path(ctx.workspace, ctx.thread), %{
          content: "hello **world**",
          idempotencyKey: "client-1"
        })
        |> json_response(201)

      assert body["content"] == "hello **world**"
      assert body["sequenceNumber"] == 1
      assert body["kind"] == "user_message"
      assert body["contentFormatVersion"] == 2
      assert body["userId"] == ctx.author.id
      assert body["threadId"] == ctx.thread.id
      assert body["idempotencyKey"] == "client-1"

      assert [%{"id" => id}] = body["messages"]
      assert id == body["id"]
    end

    test "invites mentioned users and places the invitation first", ctx do
      content = "look #{Mentions.to_token("Joe Smith", ctx.outsider.id)}"

      body =
        ctx.conn
        |> post(messages_path(ctx.workspace, ctx.thread), %{
          content: content,
          inviteUserIds: [ctx.outsider.id],
          idempotencyKey: "client-1"
        })
        |> json_response(201)

      assert body["sequenceNumber"] == 2

      # The response carries both rows written by the send, so a client that
      # missed the broadcast still renders the invitation.
      assert [invite_body, message_body] = body["messages"]
      assert invite_body["kind"] == "thread_invite"
      assert invite_body["sequenceNumber"] == 1
      assert message_body["kind"] == "user_message"
      assert message_body["id"] == body["id"]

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

    test "returns 200 with the original message when an idempotency key is replayed", ctx do
      params = %{content: "once", idempotencyKey: "client-1"}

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

    test "broadcasts the message to members and adds the invitee", ctx do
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

  describe "GET /api/workspaces/:workspace_id/threads/:thread_id/messages" do
    test "returns an empty page for a thread with no messages", ctx do
      body =
        ctx.conn
        |> get(messages_path(ctx.workspace, ctx.thread))
        |> json_response(200)

      assert body["messages"] == []
      assert body["oldestSequenceNumber"] == nil
      assert body["newestSequenceNumber"] == nil
      assert body["hasMoreBefore"] == false
      assert body["hasMoreAfter"] == false
      assert body["lastReadSequenceNumber"] == nil
    end

    test "returns 403 for a private thread the user is not a member of", ctx do
      private_thread = thread_fixture(ctx.workspace, %{name: "Private", is_private: true})
      thread_member_fixture(private_thread, ctx.member)

      body =
        ctx.conn
        |> get(messages_path(ctx.workspace, private_thread))
        |> json_response(403)

      assert body["error"] == "Not a member of this thread"
    end

    test "returns messages for a private thread the user belongs to", ctx do
      private_thread = thread_fixture(ctx.workspace, %{name: "Private", is_private: true})
      thread_member_fixture(private_thread, ctx.author)

      ctx.conn
      |> post(messages_path(ctx.workspace, private_thread), %{content: "secret"})
      |> json_response(201)

      body =
        ctx.conn
        |> get(messages_path(ctx.workspace, private_thread))
        |> json_response(200)

      assert [%{"content" => "secret"}] = body["messages"]
    end

    test "anchors the first page twenty messages before the reader's watermark", ctx do
      set_watermark(ctx.thread, ctx.author, 30)
      insert_messages(ctx.thread, ctx.author, 9..13)

      body =
        ctx.conn
        |> get(messages_path(ctx.workspace, ctx.thread) <> "?limit=3")
        |> json_response(200)

      assert Enum.map(body["messages"], & &1["sequenceNumber"]) == [10, 11, 12]
      assert body["lastReadSequenceNumber"] == 30
      assert body["oldestSequenceNumber"] == 10
      assert body["newestSequenceNumber"] == 12
      assert body["hasMoreBefore"] == true
      assert body["hasMoreAfter"] == true
    end

    test "walks back from the latest message when the reader has no watermark", ctx do
      insert_messages(ctx.thread, ctx.author, 1..5)
      set_message_count(ctx.thread, 5)

      conn =
        Plug.Test.init_test_session(ctx.conn, %{
          signed_in: true,
          workspace_id: ctx.workspace.id,
          user_id: ctx.outsider.id
        })

      body =
        conn
        |> get(messages_path(ctx.workspace, ctx.thread) <> "?limit=3")
        |> json_response(200)

      assert Enum.map(body["messages"], & &1["sequenceNumber"]) == [3, 4, 5]
      assert body["lastReadSequenceNumber"] == nil
      assert body["hasMoreBefore"] == true
      assert body["hasMoreAfter"] == false
    end

    test "pages older messages with before", ctx do
      insert_messages(ctx.thread, ctx.author, 1..5)
      set_message_count(ctx.thread, 5)

      body =
        ctx.conn
        |> get(messages_path(ctx.workspace, ctx.thread) <> "?before=3&limit=2")
        |> json_response(200)

      assert Enum.map(body["messages"], & &1["sequenceNumber"]) == [1, 2]
      assert body["oldestSequenceNumber"] == 1
      assert body["newestSequenceNumber"] == 2
      assert body["hasMoreBefore"] == false
      assert body["hasMoreAfter"] == true
    end

    test "pages newer messages with after", ctx do
      insert_messages(ctx.thread, ctx.author, 1..5)
      set_message_count(ctx.thread, 5)

      body =
        ctx.conn
        |> get(messages_path(ctx.workspace, ctx.thread) <> "?after=2&limit=2")
        |> json_response(200)

      assert Enum.map(body["messages"], & &1["sequenceNumber"]) == [3, 4]
      assert body["oldestSequenceNumber"] == 3
      assert body["newestSequenceNumber"] == 4
      assert body["hasMoreBefore"] == true
      assert body["hasMoreAfter"] == true
    end

    test "includes deleted messages", ctx do
      insert_messages(ctx.thread, ctx.author, 1..1)

      thread_message_fixture(ctx.thread, ctx.author, %{
        sequence_number: 2,
        content: "gone",
        is_deleted: true
      })

      set_message_count(ctx.thread, 2)

      body =
        ctx.conn
        |> get(messages_path(ctx.workspace, ctx.thread))
        |> json_response(200)

      assert Enum.map(body["messages"], & &1["sequenceNumber"]) == [1, 2]
      assert Enum.at(body["messages"], 1)["isDeleted"] == true
    end

    test "returns 400 for an invalid limit", ctx do
      body =
        ctx.conn
        |> get(messages_path(ctx.workspace, ctx.thread) <> "?limit=0")
        |> json_response(400)

      assert body["error"] == "Invalid limit"
    end

    test "returns 400 for an invalid cursor", ctx do
      body =
        ctx.conn
        |> get(messages_path(ctx.workspace, ctx.thread) <> "?before=abc")
        |> json_response(400)

      assert body["error"] == "Invalid cursor"
    end

    test "returns 400 when both before and after are given", ctx do
      body =
        ctx.conn
        |> get(messages_path(ctx.workspace, ctx.thread) <> "?before=1&after=2")
        |> json_response(400)

      assert body["error"] == "Invalid cursor"
    end

    test "returns 404 for an unknown thread", ctx do
      body =
        ctx.conn
        |> get(messages_path(ctx.workspace, %{id: Ecto.UUID.generate()}))
        |> json_response(404)

      assert body["error"] == "Thread not found"
    end
  end

  defp insert_messages(thread, author, sequences) do
    Enum.each(sequences, fn sequence_number ->
      thread_message_fixture(thread, author, %{
        sequence_number: sequence_number,
        content: "message #{sequence_number}"
      })
    end)
  end

  defp set_watermark(thread, user, watermark) do
    Repo.get_by!(ThreadMember, thread_id: thread.id, user_id: user.id)
    |> ThreadMember.watermark_changeset(%{
      watermark: watermark,
      watermark_updated_at: DateTime.utc_now()
    })
    |> Repo.update!()
  end

  defp set_message_count(thread, message_count) do
    thread
    |> Ecto.Changeset.change(message_count: message_count)
    |> Repo.update!()
  end

  defp messages_path(workspace, thread) do
    "/api/workspaces/#{workspace.id}/threads/#{thread.id}/messages"
  end
end
