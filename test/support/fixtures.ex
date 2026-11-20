defmodule Legato.Fixtures do
  @moduledoc """
  Factories for chat data used by the test suite.
  """

  alias Legato.Repo

  alias Legato.Chat.Schemas.{
    Thread,
    ThreadMember,
    ThreadMessage,
    User,
    Workspace
  }

  def workspace_fixture(attrs \\ %{}) do
    %Workspace{}
    |> Workspace.changeset(
      Map.merge(
        %{
          slug: "test",
          name: "Test",
          logo_url: "https://example.com/logo.png",
          status: :active,
          inserted_by: "test",
          updated_by: "test"
        },
        attrs
      )
    )
    |> Repo.insert!()
  end

  def user_fixture(workspace, attrs \\ %{}) do
    handle = Map.get(attrs, :handle, "user-#{System.unique_integer([:positive])}")

    %User{}
    |> User.changeset(
      Map.merge(
        %{
          workspace_id: workspace.id,
          email: "#{handle}@example.com",
          first_name: "Test",
          last_name: "User",
          handle: handle,
          inserted_by: "test",
          updated_by: "test"
        },
        attrs
      )
    )
    |> Repo.insert!()
  end

  def thread_fixture(workspace, attrs \\ %{}) do
    %Thread{}
    |> Thread.changeset(
      Map.merge(
        %{
          workspace_id: workspace.id,
          name: "Thread",
          inserted_by: "test",
          updated_by: "test"
        },
        attrs
      )
    )
    |> Repo.insert!()
  end

  def thread_member_fixture(thread, user, attrs \\ %{}) do
    %ThreadMember{}
    |> ThreadMember.changeset(
      Map.merge(
        %{
          workspace_id: thread.workspace_id,
          thread_id: thread.id,
          user_id: user.id,
          inserted_by: "test",
          updated_by: "test"
        },
        attrs
      )
    )
    |> Repo.insert!()
  end

  def thread_message_fixture(thread, user, attrs \\ %{}) do
    %ThreadMessage{}
    |> ThreadMessage.changeset(
      Map.merge(
        %{
          workspace_id: thread.workspace_id,
          thread_id: thread.id,
          user_id: user.id,
          sequence_number: 1,
          version: 1,
          content: "hello",
          content_format_version: 2,
          kind: "user_message",
          metadata: %{},
          inserted_by: user.id,
          updated_by: user.id
        },
        attrs
      )
    )
    |> Repo.insert!()
  end
end
