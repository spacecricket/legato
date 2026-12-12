defmodule Legato.Chat.Chat do
  @moduledoc """
  Chat context: threads, messages, mentions, and invites.
  """

  import Ecto.Query

  alias Legato.Repo
  alias Legato.Chat.{Kinds, Mentions}

  alias Legato.Chat.Schemas.{
    Thread,
    ThreadMember,
    ThreadMessage,
    ThreadMessageMention,
    User,
    Workspace
  }

  @type message_attrs :: %{
          optional(:content) => String.t(),
          optional(:idempotency_key) => String.t() | nil,
          optional(:invite_user_ids) => [String.t()]
        }

  @type post_error ::
          :thread_not_found
          | :author_not_found
          | :not_a_member
          | :invalid_content
          | :invalid_idempotency_key
          | :invalid_invite_user_ids
          | {:unknown_mentions, [String.t()]}
          | {:invalid_invites, [String.t()]}

  @type post_result :: %{
          thread: Thread.t(),
          message: ThreadMessage.t(),
          messages: [ThreadMessage.t()],
          member_ids: [String.t()],
          invited_members: [ThreadMember.t()],
          replayed?: boolean()
        }

  # 1 = plain text, 2 = markdown. System messages ignore this and are rendered
  # from `kind` + `metadata` instead.
  @content_format_version 2

  # `idempotency_key` lands in a varchar column; fail fast instead of letting
  # the insert raise a database error.
  @max_idempotency_key_length 255

  @spec get_workspace(String.t()) :: {:ok, Workspace.t()} | {:error, :not_found}
  def get_workspace(workspace_id) when is_binary(workspace_id) do
    case Repo.get_by(Workspace, id: workspace_id, status: :active) do
      nil ->
        {:error, :not_found}

      %Workspace{} = workspace ->
        {:ok, workspace}
    end
  end

  @spec get_user(String.t(), String.t()) :: {:ok, User.t()} | {:error, :not_found}
  def get_user(workspace_id, user_id) when is_binary(workspace_id) and is_binary(user_id) do
    case Repo.get_by(User, id: user_id, workspace_id: workspace_id) do
      nil ->
        {:error, :not_found}

      %User{} = user ->
        {:ok, user}
    end
  end

  @spec get_all_users(String.t()) :: {:ok, [User.t()]}
  def get_all_users(workspace_id) when is_binary(workspace_id) do
    {:ok, Repo.all_by(User, workspace_id: workspace_id)}
  end

  @doc """
  Posts a message to a thread on behalf of `author_id`.

  Mentions are parsed out of `content` server-side; the client's
  `:invite_user_ids` is only a request to add people, and every id in it must
  already appear as a mention in the content.

  Options:

    * `:content` - raw markdown, including `@[Name](user:<uuid>)` tokens
    * `:idempotency_key` - caller-generated key used to deduplicate retries,
      scoped to the thread and author
    * `:invite_user_ids` - mentioned users to add to the thread before the
      message lands

  Returns `{:ok, result}` where `result` carries the inserted messages, the
  updated thread, and the member/mention lists needed to broadcast the change.
  """
  @spec post_thread_message(String.t(), String.t(), String.t(), message_attrs()) ::
          {:ok, post_result()} | {:error, post_error()}
  def post_thread_message(workspace_id, thread_id, author_id, attrs)
      when is_binary(workspace_id) and is_binary(thread_id) and is_binary(author_id) do
    content = blank_to_string(Map.get(attrs, :content))

    with {:ok, idempotency_key} <- normalize_idempotency_key(Map.get(attrs, :idempotency_key)),
         {:ok, invite_user_ids} <-
           normalize_invite_user_ids(Map.get(attrs, :invite_user_ids, [])) do
      Repo.transaction(fn ->
        thread = lock_thread(workspace_id, thread_id) || Repo.rollback(:thread_not_found)
        author = Repo.get(User, author_id) || Repo.rollback(:author_not_found)

        member_ids = active_member_ids(thread.id)

        if author_id not in member_ids, do: Repo.rollback(:not_a_member)
        if String.trim(content) == "", do: Repo.rollback(:invalid_content)

        # Scoped to the author: two people using the same idempotency key is a
        # caller bug, and replaying someone else's message would be the wrong
        # answer.
        existing =
          idempotency_key &&
            Repo.get_by(ThreadMessage,
              thread_id: thread.id,
              user_id: author_id,
              idempotency_key: idempotency_key
            )

        case existing do
          %ThreadMessage{} = existing ->
            %{
              thread: thread,
              message: existing,
              messages: [existing],
              member_ids: member_ids,
              invited_members: [],
              replayed?: true
            }

          _ ->
            create_message!(%{
              thread: thread,
              author: author,
              content: content,
              idempotency_key: idempotency_key,
              invite_user_ids: invite_user_ids,
              member_ids: member_ids
            })
        end
      end)
    end
  end

  defp create_message!(%{
         thread: thread,
         author: author,
         content: content,
         idempotency_key: idempotency_key,
         invite_user_ids: invite_user_ids,
         member_ids: member_ids
       }) do
    mentioned_ids = Mentions.parse(content)
    mentioned_users = fetch_mentioned_users!(thread.workspace_id, mentioned_ids)

    invitees = resolve_invitees!(invite_user_ids, mentioned_ids, member_ids, mentioned_users)

    # The first sequence number owned by this send. Invitations are placed
    # before the message so a recipient is a member by the time it lands.
    # `message_count` should already equal the highest sequence number; taking
    # the max keeps a drifted counter from colliding with an existing message.
    base_sequence = max(thread.message_count, last_sequence_number(thread.id))
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    {invite_pairs, next_sequence} =
      Enum.map_reduce(invitees, base_sequence + 1, fn invitee, sequence ->
        member = insert_thread_member!(thread, invitee.id, author.id, sequence, now)

        message =
          insert_message!(
            thread,
            author,
            Kinds.thread_invite(),
            invitation_text(author, invitee),
            sequence,
            %{"invited_user_id" => invitee.id, "invited_by_user_id" => author.id}
          )

        {{message, member}, sequence + 1}
      end)

    {invite_messages, invited_members} = Enum.unzip(invite_pairs)
    invited_ids = Enum.map(invited_members, & &1.user_id)

    message =
      insert_message!(thread, author, Kinds.user_message(), content, next_sequence, %{},
        idempotency_key: idempotency_key
      )

    insert_mentions!(thread, message, author.id, mentioned_ids, member_ids, invited_ids)

    updated_thread = update_thread_counters!(thread, next_sequence, now)
    advance_watermark!(thread, author.id, next_sequence, now)

    %{
      thread: updated_thread,
      message: message,
      messages: invite_messages ++ [message],
      member_ids: Enum.uniq(member_ids ++ invited_ids),
      invited_members: invited_members,
      replayed?: false
    }
  end

  defp lock_thread(workspace_id, thread_id) do
    from(t in Thread,
      where: t.id == ^thread_id and t.workspace_id == ^workspace_id and not t.is_deleted,
      lock: "FOR UPDATE"
    )
    |> Repo.one()
  end

  defp last_sequence_number(thread_id) do
    max_sequence =
      from(m in ThreadMessage,
        where: m.thread_id == ^thread_id,
        select: max(m.sequence_number)
      )
      |> Repo.one()

    max_sequence || 0
  end

  defp active_member_ids(thread_id) do
    from(tm in ThreadMember,
      where: tm.thread_id == ^thread_id and not tm.is_deleted,
      select: tm.user_id
    )
    |> Repo.all()
  end

  defp fetch_mentioned_users!(_workspace_id, []), do: []

  defp fetch_mentioned_users!(workspace_id, mentioned_ids) do
    users =
      from(u in User,
        where: u.id in ^mentioned_ids and u.workspace_id == ^workspace_id and not u.is_deleted
      )
      |> Repo.all()

    case mentioned_ids -- Enum.map(users, & &1.id) do
      [] -> users
      unknown -> Repo.rollback({:unknown_mentions, unknown})
    end
  end

  # Invites are only honoured for users the author actually mentioned. Inviting
  # an existing member is a no-op rather than an error, so two people inviting
  # the same person at once both succeed.
  defp resolve_invitees!([], _mentioned_ids, _member_ids, _mentioned_users), do: []

  defp resolve_invitees!(invite_user_ids, mentioned_ids, member_ids, mentioned_users) do
    case invite_user_ids -- mentioned_ids do
      [] -> :ok
      unmentioned -> Repo.rollback({:invalid_invites, unmentioned})
    end

    targets = invite_user_ids -- member_ids
    Enum.filter(mentioned_users, &(&1.id in targets))
  end

  defp insert_thread_member!(thread, user_id, inviter_id, watermark, now) do
    attrs = %{
      workspace_id: thread.workspace_id,
      thread_id: thread.id,
      user_id: user_id,
      watermark: watermark,
      watermark_updated_at: now,
      is_deleted: false,
      inserted_by: inviter_id,
      updated_by: inviter_id
    }

    case Repo.get_by(ThreadMember, thread_id: thread.id, user_id: user_id) do
      nil ->
        %ThreadMember{}
        |> ThreadMember.changeset(attrs)
        |> Repo.insert!()

      %ThreadMember{} = existing ->
        existing
        |> ThreadMember.changeset(attrs)
        |> Repo.update!()
    end
  end

  defp insert_message!(thread, author, kind, content, sequence, metadata, opts \\ []) do
    %ThreadMessage{}
    |> ThreadMessage.changeset(%{
      workspace_id: thread.workspace_id,
      thread_id: thread.id,
      user_id: author.id,
      sequence_number: sequence,
      version: 1,
      content: content,
      content_format_version: @content_format_version,
      kind: kind,
      metadata: metadata,
      idempotency_key: Keyword.get(opts, :idempotency_key),
      inserted_by: author.id,
      updated_by: author.id
    })
    |> Repo.insert!()
  end

  defp insert_mentions!(thread, message, author_id, mentioned_ids, member_ids, invited_ids) do
    Enum.each(mentioned_ids, fn mentioned_user_id ->
      %ThreadMessageMention{}
      |> ThreadMessageMention.changeset(%{
        workspace_id: thread.workspace_id,
        thread_id: thread.id,
        thread_message_id: message.id,
        mentioned_user_id: mentioned_user_id,
        status: mention_status(mentioned_user_id, member_ids, invited_ids),
        inserted_by: author_id,
        updated_by: author_id
      })
      |> Repo.insert!()
    end)
  end

  defp mention_status(user_id, member_ids, invited_ids) do
    cond do
      user_id in member_ids -> Kinds.mention_member()
      user_id in invited_ids -> Kinds.mention_invited()
      true -> Kinds.mention_not_invited()
    end
  end

  defp update_thread_counters!(thread, message_count, now) do
    thread
    |> Thread.update_on_message_changeset(%{message_count: message_count, last_message_at: now})
    |> Repo.update!()
  end

  # The author should not see their own message as unread.
  defp advance_watermark!(thread, user_id, sequence_number, now) do
    case Repo.get_by(ThreadMember, thread_id: thread.id, user_id: user_id) do
      %ThreadMember{} = member when member.watermark < sequence_number ->
        member
        |> ThreadMember.watermark_changeset(%{
          watermark: sequence_number,
          watermark_updated_at: now
        })
        |> Repo.update!()

      _ ->
        :ok
    end
  end

  defp invitation_text(author, invitee) do
    "#{display_name(author)} invited #{display_name(invitee)} to this thread"
  end

  defp display_name(%User{first_name: first_name, last_name: last_name, handle: handle}) do
    cond do
      present?(first_name) and present?(last_name) -> "#{first_name} #{last_name}"
      present?(first_name) -> first_name
      true -> "@#{handle}"
    end
  end

  defp present?(value), do: is_binary(value) and String.trim(value) != ""

  defp blank_to_string(value) when is_binary(value), do: value
  defp blank_to_string(_value), do: ""

  defp normalize_idempotency_key(nil), do: {:ok, nil}

  defp normalize_idempotency_key(value) when is_binary(value) do
    cond do
      String.trim(value) == "" -> {:ok, nil}
      String.length(value) > @max_idempotency_key_length -> {:error, :invalid_idempotency_key}
      true -> {:ok, value}
    end
  end

  defp normalize_idempotency_key(_value), do: {:error, :invalid_idempotency_key}

  defp normalize_invite_user_ids(nil), do: {:ok, []}

  defp normalize_invite_user_ids(value) when is_list(value) do
    value
    |> Enum.reduce_while({:ok, []}, fn candidate, {:ok, ids} ->
      case Ecto.UUID.cast(candidate) do
        {:ok, user_id} -> {:cont, {:ok, [user_id | ids]}}
        :error -> {:halt, {:error, :invalid_invite_user_ids}}
      end
    end)
    |> case do
      {:ok, ids} -> {:ok, ids |> Enum.reverse() |> Enum.uniq()}
      {:error, reason} -> {:error, reason}
    end
  end

  defp normalize_invite_user_ids(_value), do: {:error, :invalid_invite_user_ids}
end
