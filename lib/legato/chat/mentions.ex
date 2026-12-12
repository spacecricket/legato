defmodule Legato.Chat.Mentions do
  @moduledoc """
  Mention tokens are stored inline in message content as
  `@[Display Name](user:<uuid>)`.

  The display name is rendered as plain text, so the token degrades to
  "Display Name" in previews, search projections, and plain-text copies. The
  uuid is what makes a mention a real mention rather than text that happens to
  start with an `@`.
  """

  @token ~r/@\[([^\]\n]{1,200})\]\(user:([^)\s]+)\)/

  @doc """
  Returns the distinct user ids referenced by mention tokens in `content`.

  Tokens whose uuid does not parse are ignored, which leaves them as literal
  text. Resolving the ids against the workspace is the caller's job.
  """
  @spec parse(term()) :: [String.t()]
  def parse(content) when is_binary(content) do
    @token
    |> Regex.scan(content, capture: :all_but_first)
    |> Enum.flat_map(fn [_display_name, uuid] ->
      case Ecto.UUID.cast(uuid) do
        {:ok, user_id} -> [user_id]
        :error -> []
      end
    end)
    |> Enum.uniq()
  end

  def parse(_content), do: []

  @doc """
  Builds the canonical mention token for `display_name` and `user_id`.
  """
  @spec to_token(String.t(), String.t()) :: String.t()
  def to_token(display_name, user_id) when is_binary(display_name) and is_binary(user_id) do
    "@[#{display_name}](user:#{user_id})"
  end
end
