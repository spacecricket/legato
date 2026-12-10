defmodule Legato.ChatTest do
  use Legato.DataCase, async: true

  import Legato.Fixtures

  alias Legato.Chat.Chat
  alias Legato.Chat.Mentions
  alias Legato.Chat.Schemas.{Thread, ThreadMember, ThreadMessage, ThreadMessageMention}
  alias Legato.Repo

  setup do
    workspace = workspace_fixture()

    author =
      user_fixture(workspace, %{first_name: "Alice", last_name: "Anderson", handle: "alice"})

    member = user_fixture(workspace, %{first_name: "Bob", last_name: "Brown", handle: "bob"})
    outsider = user_fixture(workspace, %{first_name: "Joe", last_name: "Smith", handle: "joe"})

    thread = thread_fixture(workspace, %{name: "Design"})
    thread_member_fixture(thread, author)
    thread_member_fixture(thread, member)

    %{
      workspace: workspace,
      thread: thread,
      author: author,
      member: member,
      outsider: outsider
    }
  end

  describe "post_thread_message/4" do
    test "appends a plain message at the next sequence number", ctx do
      assert {:ok, result} =
               Chat.post_thread_message(ctx.workspace.id, ctx.thread.id, ctx.author.id, %{
                 content: "hello there"
               })

      assert result.message.sequence_number == 1
      assert result.message.kind == "user_message"
      assert result.message.content_format_version == 2
      assert result.messages == [result.message]

      thread = Repo.get!(Thread, ctx.thread.id)
      assert thread.message_count == 1
      assert thread.last_message_at

      # The author should not see their own message as unread.
      assert watermark(ctx.thread.id, ctx.author.id) == 1
      # Other members are left unread.
      assert watermark(ctx.thread.id, ctx.member.id) == 0
    end

    test "puts the invitation before the message and seeds the invitee watermark", ctx do
      content = "take a look #{Mentions.to_token("Joe Smith", ctx.outsider.id)}"

      assert {:ok, result} =
               Chat.post_thread_message(ctx.workspace.id, ctx.thread.id, ctx.author.id, %{
                 content: content,
                 invite_user_ids: [ctx.outsider.id]
               })

      assert [invite, message] = result.messages
      assert invite.kind == "thread_invite"
      assert invite.sequence_number == 1
      assert invite.content == "Alice Anderson invited Joe Smith to this thread"

      assert invite.metadata == %{
               "invited_user_id" => ctx.outsider.id,
               "invited_by_user_id" => ctx.author.id
             }

      assert message.sequence_number == 2
      assert message.kind == "user_message"

      thread = Repo.get!(Thread, ctx.thread.id)
      assert thread.message_count == 2
      assert watermark(ctx.thread.id, ctx.author.id) == 2
      # The invite itself is already read; the message that named them is the
      # first unread for the invitee.
      assert watermark(ctx.thread.id, ctx.outsider.id) == 1
      assert [member] = result.invited_members
      assert member.user_id == ctx.outsider.id
    end

    test "records mention status for members, invitees, and uninvited users", ctx do
      content =
        [
          Mentions.to_token("Bob Brown", ctx.member.id),
          Mentions.to_token("Joe Smith", ctx.outsider.id),
          Mentions.to_token("Alice Anderson", ctx.author.id)
        ]
        |> Enum.join(" ")

      assert {:ok, %{message: message}} =
               Chat.post_thread_message(ctx.workspace.id, ctx.thread.id, ctx.author.id, %{
                 content: content
               })

      statuses =
        from(m in ThreadMessageMention,
          where: m.thread_message_id == ^message.id,
          select: {m.mentioned_user_id, m.status}
        )
        |> Repo.all()
        |> Map.new()

      assert statuses == %{
               ctx.member.id => "member",
               ctx.outsider.id => "not_invited",
               ctx.author.id => "member"
             }
    end

    test "marks invited mentions as invited", ctx do
      content = Mentions.to_token("Joe Smith", ctx.outsider.id)

      assert {:ok, %{message: message}} =
               Chat.post_thread_message(ctx.workspace.id, ctx.thread.id, ctx.author.id, %{
                 content: content,
                 invite_user_ids: [ctx.outsider.id]
               })

      mention =
        Repo.get_by!(ThreadMessageMention,
          thread_message_id: message.id,
          mentioned_user_id: ctx.outsider.id
        )

      assert mention.status == "invited"
    end

    test "rejects invitations for users who were not mentioned", ctx do
      assert {:error, {:invalid_invites, [user_id]}} =
               Chat.post_thread_message(ctx.workspace.id, ctx.thread.id, ctx.author.id, %{
                 content: "no mentions here",
                 invite_user_ids: [ctx.outsider.id]
               })

      assert user_id == ctx.outsider.id
      refute Repo.get_by(ThreadMember, thread_id: ctx.thread.id, user_id: ctx.outsider.id)
    end

    test "rejects mentions of users outside the workspace", ctx do
      other_workspace = workspace_fixture(%{slug: "other", name: "Other"})
      stranger = user_fixture(other_workspace, %{handle: "stranger"})

      assert {:error, {:unknown_mentions, [user_id]}} =
               Chat.post_thread_message(ctx.workspace.id, ctx.thread.id, ctx.author.id, %{
                 content: Mentions.to_token("Stranger", stranger.id)
               })

      assert user_id == stranger.id
    end

    test "treats inviting an existing member as a no-op", ctx do
      content = Mentions.to_token("Bob Brown", ctx.member.id)

      assert {:ok, result} =
               Chat.post_thread_message(ctx.workspace.id, ctx.thread.id, ctx.author.id, %{
                 content: content,
                 invite_user_ids: [ctx.member.id]
               })

      assert [message] = result.messages
      assert message.sequence_number == 1
      assert result.invited_members == []
    end

    test "rejects authors who are not thread members", ctx do
      assert {:error, :not_a_member} =
               Chat.post_thread_message(ctx.workspace.id, ctx.thread.id, ctx.outsider.id, %{
                 content: "sneaking in"
               })
    end

    test "rejects blank content", ctx do
      assert {:error, :invalid_content} =
               Chat.post_thread_message(ctx.workspace.id, ctx.thread.id, ctx.author.id, %{
                 content: "   "
               })
    end

    test "returns the original message when an idempotency key is replayed", ctx do
      attrs = %{content: "only once", idempotency_key: "client-1"}

      assert {:ok, first} =
               Chat.post_thread_message(ctx.workspace.id, ctx.thread.id, ctx.author.id, attrs)

      assert {:ok, second} =
               Chat.post_thread_message(ctx.workspace.id, ctx.thread.id, ctx.author.id, attrs)

      refute first.replayed?
      assert second.replayed?
      assert second.message.id == first.message.id
      assert Repo.aggregate(ThreadMessage, :count) == 1

      thread = Repo.get!(Thread, ctx.thread.id)
      assert thread.message_count == 1
    end

    test "returns :thread_not_found for threads in another workspace", ctx do
      other_workspace = workspace_fixture(%{slug: "other", name: "Other"})

      assert {:error, :thread_not_found} =
               Chat.post_thread_message(other_workspace.id, ctx.thread.id, ctx.author.id, %{
                 content: "wrong workspace"
               })
    end

    test "scopes idempotency keys to the author", ctx do
      attrs = %{content: "from bob", idempotency_key: "shared-idempotency-key"}

      assert {:ok, _result} =
               Chat.post_thread_message(ctx.workspace.id, ctx.thread.id, ctx.member.id, attrs)

      assert {:ok, result} =
               Chat.post_thread_message(ctx.workspace.id, ctx.thread.id, ctx.author.id, %{
                 content: "from alice",
                 idempotency_key: "shared-idempotency-key"
               })

      refute result.replayed?
      assert result.message.content == "from alice"
      assert result.message.sequence_number == 2
    end

    test "rejects an over-long idempotency key instead of raising", ctx do
      assert {:error, :invalid_idempotency_key} =
               Chat.post_thread_message(ctx.workspace.id, ctx.thread.id, ctx.author.id, %{
                 content: "hi",
                 idempotency_key: String.duplicate("a", 256)
               })
    end

    test "rejects malformed invite user ids instead of raising", ctx do
      content = Mentions.to_token("Joe Smith", ctx.outsider.id)

      assert {:error, :invalid_invite_user_ids} =
               Chat.post_thread_message(ctx.workspace.id, ctx.thread.id, ctx.author.id, %{
                 content: content,
                 invite_user_ids: ["not-a-uuid"]
               })
    end
  end

  describe "Mentions.parse/1" do
    test "extracts distinct user ids and ignores malformed tokens" do
      id = Ecto.UUID.generate()

      content = """
      hi @[Joe Smith](user:#{id}) and @[Joe again](user:#{id})
      broken @[Nobody](user:not-a-uuid) and plain @joe
      """

      assert Mentions.parse(content) == [id]
    end

    test "returns an empty list when there are no mentions" do
      assert Mentions.parse("no mentions") == []
      assert Mentions.parse(nil) == []
    end
  end

  defp watermark(thread_id, user_id) do
    Repo.get_by!(ThreadMember, thread_id: thread_id, user_id: user_id).watermark
  end
end
