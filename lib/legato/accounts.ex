defmodule Legato.Accounts do
  @moduledoc """
  User lookup and sign-in code lifecycle.
  """

  import Ecto.Query

  alias Legato.Repo
  alias Legato.Chat.Schemas.{SignInCode, User}

  @spec get_user_by_email(String.t()) :: {:ok, User.t()} | {:error, :not_found}
  def get_user_by_email(email) when is_binary(email) do
    User
    |> join(:inner, [u], w in assoc(u, :workspace))
    |> where([u, w], u.email == ^email and not u.is_deleted and w.status == :active)
    |> Repo.one()
    |> case do
      nil -> {:error, :not_found}
      user -> {:ok, user}
    end
  end

  @spec insert_sign_in_code(integer(), String.t(), String.t(), User.t()) ::
          {:ok, SignInCode.t()} | {:error, Ecto.Changeset.t()}
  def insert_sign_in_code(code, code_key, device_fingerprint, %User{} = user) do
    expires_at = DateTime.utc_now() |> DateTime.shift(minute: 5)

    params = %{
      "workspace_id" => user.workspace_id,
      "user_id" => user.id,
      "code" => code,
      "code_key" => code_key,
      "device_fingerprint" => device_fingerprint,
      "expires_at" => expires_at
    }

    with {:ok, sign_in_code} <- Repo.insert(SignInCode.changeset(%SignInCode{}, params)) do
      {:ok, Repo.preload(sign_in_code, [:workspace, :user])}
    end
  end

  @spec get_active_sign_in_code(String.t() | nil, String.t(), String.t()) ::
          {:ok, SignInCode.t()} | {:error, :not_found}
  def get_active_sign_in_code(code_key, code, device_fingerprint) do
    now = DateTime.utc_now()
    code_int = String.to_integer(code)

    SignInCode
    |> where(
      [s],
      s.code_key == ^code_key and
        s.code == ^code_int and
        is_nil(s.verified_at) and
        s.expires_at > ^now and
        s.device_fingerprint == ^device_fingerprint
    )
    |> Repo.one()
    |> case do
      nil -> {:error, :not_found}
      sign_in_code -> {:ok, Repo.preload(sign_in_code, [:workspace, :user])}
    end
  end

  @spec verify_sign_in_code(SignInCode.t()) ::
          {:ok, SignInCode.t()} | {:error, Ecto.Changeset.t()}
  def verify_sign_in_code(%SignInCode{} = sign_in_code) do
    now = DateTime.utc_now()

    attrs = %{
      "verified_at" => now
    }

    SignInCode.verification_changeset(sign_in_code, attrs)
    |> Repo.update()
  end
end
