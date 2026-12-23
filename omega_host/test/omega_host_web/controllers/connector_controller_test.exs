defmodule OmegaHostWeb.ConnectorControllerTest do
  use OmegaHostWeb.ConnCase, async: false

  @token "test-connector-token-not-a-real-secret"

  setup do
    token_path =
      Path.join(
        System.tmp_dir!(),
        "omega-host-connector-token-test-#{System.unique_integer([:positive])}"
      )

    File.write!(token_path, @token <> "\n")
    previous = Application.get_env(:omega_host, OmegaHost.ConnectorSurface)
    Application.put_env(:omega_host, OmegaHost.ConnectorSurface, token_path: token_path)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:omega_host, OmegaHost.ConnectorSurface, previous),
        else: Application.delete_env(:omega_host, OmegaHost.ConnectorSurface)

      File.rm(token_path)
    end)

    :ok
  end

  test "the surface does not exist when no token file is configured", %{conn: conn} do
    Application.put_env(:omega_host, OmegaHost.ConnectorSurface,
      token_path: "/nonexistent/omega-host-connector-token"
    )

    conn = get(conn, "/connector/tools")
    assert json_response(conn, 404)["error"] =~ "not configured"
  end

  test "a missing or wrong bearer token is refused", %{conn: conn} do
    assert json_response(get(conn, "/connector/tools"), 401)["error"] == "unauthorized"

    conn =
      conn
      |> put_req_header("authorization", "Bearer wrong-token")
      |> get("/connector/tools")

    assert json_response(conn, 401)["error"] == "unauthorized"
  end

  test "the kept surface is enumerable with the token", %{conn: conn} do
    conn =
      conn
      |> put_req_header("authorization", "Bearer " <> @token)
      |> get("/connector/tools")

    body = json_response(conn, 200)
    assert body["surface"] == "omega-host-connector/1.0.0"
    assert "qua_gates_run" in body["tools"]
    assert "lead_roster_status" in body["tools"]
    # Cosmo Tool Manipulation W3: the bounded action surface joins
    # the served set (14 -> 17); nothing else does.
    assert "skill_read" in body["tools"]
    assert "forge_run" in body["tools"]
    assert "dispatch" in body["tools"]
    assert length(body["tools"]) == 17
  end

  test "a kept tool runs through the surface", %{conn: conn} do
    conn =
      conn
      |> put_req_header("authorization", "Bearer " <> @token)
      |> post("/connector/tools/run", %{"tool" => "qua_secret_scan", "args" => %{}})

    body = json_response(conn, 200)
    assert body["ok"] == true
    assert body["result"]["tool"] == "qua_secret_scan"
  end

  test "dispatch refuses when no principal is configured, proceeds to the ledger gate when one is (F-60)", %{conn: conn} do
    args = %{"seat" => "ember", "task" => "work", "idempotency_key" => "k-f60"}
    conn = conn |> put_req_header("authorization", "Bearer " <> @token) |> post("/connector/tools/run", %{"tool" => "dispatch", "args" => args})
    assert json_response(conn, 422)["error"] =~ "authenticated"

    Application.put_env(:omega_host, OmegaHost.ConnectorSurface,
      token_path: Application.get_env(:omega_host, OmegaHost.ConnectorSurface)[:token_path],
      token_principals: %{@token => "alice"}
    )

    conn = build_conn() |> put_req_header("authorization", "Bearer " <> @token) |> post("/connector/tools/run", %{"tool" => "dispatch", "args" => args})
    assert json_response(conn, 422)["error"] =~ "ledger disabled"
  end

  test "an archived tool is refused by the surface, not served", %{conn: conn} do
    conn =
      conn
      |> put_req_header("authorization", "Bearer " <> @token)
      |> post("/connector/tools/run", %{"tool" => "omega_command", "args" => %{}})

    body = json_response(conn, 422)
    assert body["ok"] == false
    assert body["error"] =~ "archived"
  end
end
