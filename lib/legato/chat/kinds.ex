defmodule Legato.Chat.Kinds do
  @moduledoc """
  Persisted string values for message kinds and mention statuses.

  These values live in the database, so they stay strings rather than atoms.
  Keeping them in one module keeps the schema validations and the write path
  referring to the same set of values.
  """

  def user_message, do: "user_message"
  def thread_invite, do: "thread_invite"
  def thread_member_added, do: "thread_member_added"

  def mention_member, do: "member"
  def mention_invited, do: "invited"
  def mention_not_invited, do: "not_invited"

  def message_kinds, do: [user_message(), thread_invite(), thread_member_added()]
  def mention_statuses, do: [mention_member(), mention_invited(), mention_not_invited()]
end
