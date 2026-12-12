defmodule LegatoWeb.SignInControllerTest do
  use LegatoWeb.ConnCase, async: true

  @signed_in_session %{
    signed_in: true,
    workspace_slug: "acme",
    workspace_id: "workspace-id",
    user_id: "user-id",
    token: "socket-token"
  }

  describe "GET /api/sign-in/token" do
    test "returns the session token when the workspace slug matches", %{conn: conn} do
      conn =
        conn
        |> Plug.Test.init_test_session(@signed_in_session)
        |> get("/api/sign-in/token?workspace_slug=acme")

      assert json_response(conn, 200) == %{
               "token" => "socket-token",
               "workspaceId" => "workspace-id",
               "userId" => "user-id"
             }
    end

    test "returns 400 when the workspace slug does not match the session", %{conn: conn} do
      conn =
        conn
        |> Plug.Test.init_test_session(@signed_in_session)
        |> get("/api/sign-in/token?workspace_slug=other")

      assert json_response(conn, 400) == %{
               "error" => "Workspace slug does not match the session"
             }
    end

    test "returns 401 when the session is not signed in", %{conn: conn} do
      conn =
        conn
        |> Plug.Test.init_test_session(%{signed_in: false})
        |> get("/api/sign-in/token?workspace_slug=acme")

      assert json_response(conn, 401) == %{"error" => "Not signed in"}
    end
  end
end
