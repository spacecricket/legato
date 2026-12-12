defmodule LegatoWeb.SignInController do
  use LegatoWeb, :controller
  require Logger
  alias Legato.{Accounts, Emails}
  alias Legato.Chat.Schemas.{SignInCode, User}

  def start(conn, %{"email" => email}) when is_binary(email) do
    with :not_signed_in <- check_auth(conn, email),
         code <- Enum.random(100_000..999_999),
         code_key <- Ecto.UUID.generate(),
         {:ok, %User{} = user} <- Accounts.get_user_by_email(email),
         device_fingerprint <- generate_device_fingerprint(conn),
         {:ok, %SignInCode{} = _sign_in_code} <-
           Accounts.insert_sign_in_code(code, code_key, device_fingerprint, user),
         {:ok, _result} <- Emails.verify_sign_in(user, code) do
      conn
      |> put_session(:email, email)
      |> put_session(:code_key, code_key)
      |> put_session(:signed_in, false)
      |> render(:status, status: "pending-verification")
    else
      # User is already authenticated
      :already_signed_in ->
        workspace_slug = get_session(conn, :workspace_slug)

        conn
        |> render(:status_and_slug, status: "signed-in", workspace_slug: workspace_slug)

      # We lie to the client to prevent user-enumeration attacks, but log it internally.
      {:error, :not_found} ->
        # We generate a fake token hash so the response structure doesn't leak information.
        decoy_code_key = Ecto.UUID.generate()

        conn
        |> put_session(:email, email)
        |> put_session(:code_key, decoy_code_key)
        |> put_session(:signed_in, false)
        |> render(:status, status: "pending-verification")

      # Database Failure
      {:error, %Ecto.Changeset{} = changeset} ->
        Logger.error(
          "Database constraint failed while storing token for #{get_hashed_email(email)}: #{inspect(changeset.errors)}"
        )

        handle_sign_in_error(
          conn,
          email,
          :internal_server_error,
          "Unable to process request at this time."
        )

      # Email Delivery Failure
      {:error, :delivery_failed} ->
        Logger.error(
          "Failed to dispatch sign-in verification link email to #{get_hashed_email(email)}."
        )

        handle_sign_in_error(
          conn,
          email,
          :service_unavailable,
          "Sign-in verification email delivery failed. Please try again shortly."
        )

      # Catch-all
      {:error, reason} ->
        Logger.error(
          "Unexpected error starting sign-in for #{get_hashed_email(email)}: #{inspect(reason)}"
        )

        handle_sign_in_error(conn, email, :internal_server_error, "An unexpected error occurred.")
    end
  end

  def verify(conn, %{"email" => email, "code" => code}) do
    with code_key <- get_session(conn, :code_key),
         device_fingerprint <- generate_device_fingerprint(conn),
         {:ok, %SignInCode{} = sign_in_code} <-
           Accounts.get_active_sign_in_code(code_key, code, device_fingerprint),
         {:ok, _} <- Accounts.verify_sign_in_code(sign_in_code) do
      user_id = sign_in_code.user_id
      workspace_id = sign_in_code.workspace_id
      workspace_slug = sign_in_code.workspace.slug

      payload = %{
        user_id: user_id,
        workspace_slug: workspace_slug
      }

      token = Phoenix.Token.sign(conn, "workspace socket", payload)

      conn
      |> put_session(:signed_in, true)
      |> put_session(:user_id, user_id)
      |> put_session(:workspace_id, workspace_id)
      |> put_session(:workspace_slug, workspace_slug)
      |> put_session(:token, token)
      |> render(:status_and_slug, %{status: "signed-in", workspace_slug: workspace_slug})
    else
      {:error, reason} ->
        Logger.error(
          "Unexpected error verifying sign-in code #{code} for email #{get_hashed_email(email)}: #{inspect(reason)}"
        )

        conn
        |> json(%{status: "error", error: "An unexpected error occurred."})
    end
  end

  def token(conn, %{"workspace_slug" => workspace_slug}) do
    with true <- get_session(conn, :signed_in),
         ^workspace_slug <- get_session(conn, :workspace_slug),
         workspace_id <- get_session(conn, :workspace_id),
         user_id <- get_session(conn, :user_id),
         token <- get_session(conn, :token) do
      # Success: Signed in AND session's workspace_slug matches query param
      render(conn, :token, %{token: token, workspace_id: workspace_id, user_id: user_id})
    else
      false ->
        conn
        |> put_status(:unauthorized)
        |> json(%{error: "Not signed in"})

      nil ->
        conn
        |> put_status(:bad_request)
        |> json(%{error: "Session is missing some properties"})

      _slug_mismatch ->
        conn
        |> put_status(:bad_request)
        |> json(%{error: "Workspace slug does not match the session"})
    end
  end

  defp check_auth(conn, email) do
    if get_session(conn, :email) == email and get_session(conn, :signed_in) do
      :already_signed_in
    else
      :not_signed_in
    end
  end

  defp generate_device_fingerprint(conn) do
    # 1. Determine the real IP, looking behind proxies first
    ip_string =
      case get_req_header(conn, "x-forwarded-for") do
        [forwarded_ips | _] ->
          # The header can contain a comma-separated list (e.g., "client, proxy1, proxy2")
          # The first IP in the list is the original client
          forwarded_ips
          |> String.split(",")
          |> List.first()
          |> String.trim()

        _empty_or_missing ->
          # Fallback to direct connection IP if no proxy header exists
          conn.remote_ip |> :inet.ntoa() |> to_string()
      end

    # 2. Extract key identifying headers
    user_agent = get_req_header(conn, "user-agent") |> List.first() || "unknown"
    accept_lang = get_req_header(conn, "accept-language") |> List.first() || "unknown"

    # 3. Combine elements into a single deterministic string
    fingerprint_raw = "#{ip_string}||#{user_agent}||#{accept_lang}"

    # 4. Hash using SHA256 and output as hex digits
    :crypto.hash(:sha256, fingerprint_raw) |> Base.encode16()
  end

  defp handle_sign_in_error(conn, email, status, client_message) do
    conn
    |> put_session(:email, email)
    |> put_session(:signed_in, false)
    |> put_status(status)
    |> json(%{status: "error", error: client_message})
  end

  defp get_hashed_email(email) do
    email
    |> String.trim()
    |> String.downcase()
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
  end
end
