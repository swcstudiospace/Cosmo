defmodule CosmoHostWeb.ConnectorControllerTest do
  use CosmoHostWeb.ConnCase, async: false

  @token "test-connector-token-not-a-real-secret"

  setup do
    token_path =
      Path.join(
        System.tmp_dir!(),
        "omega-host-connector-token-test-#{System.unique_integer([:positive])}"
      )

    File.write!(token_path, @token <> "\n")
    File.chmod!(token_path, 0o600)
    previous = Application.get_env(:cosmo_host, CosmoHost.ConnectorSurface)
    Application.put_env(:cosmo_host, CosmoHost.ConnectorSurface, token_path: token_path)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:cosmo_host, CosmoHost.ConnectorSurface, previous),
        else: Application.delete_env(:cosmo_host, CosmoHost.ConnectorSurface)

      File.rm(token_path)
    end)

    %{token_path: token_path}
  end

  defp authed(conn), do: put_req_header(conn, "authorization", "Bearer " <> @token)

  defp allow(token_path, tools) do
    Application.put_env(:cosmo_host, CosmoHost.ConnectorSurface,
      token_path: token_path,
      allow_tools: tools
    )
  end

  test "a token file others can read, or a symlink, configures no surface", %{
    conn: conn,
    token_path: path
  } do
    File.chmod!(path, 0o644)
    assert conn |> authed() |> get("/connector/tools") |> json_response(404)

    File.chmod!(path, 0o600)
    link = path <> "-link"
    File.ln_s!(path, link)
    on_exit(fn -> File.rm(link) end)
    Application.put_env(:cosmo_host, CosmoHost.ConnectorSurface, token_path: link)
    assert conn |> authed() |> get("/connector/tools") |> json_response(404)
  end

  test "writing, executing and external tools are refused until opted in", %{
    conn: conn,
    token_path: path
  } do
    for tool <- ["qua_gates_run", "forge_run", "dispatch"] do
      response =
        conn |> authed() |> post("/connector/tools/run", %{"tool" => tool, "args" => %{}})

      assert json_response(response, 403)["error"] =~ "allowlist"
    end

    allow(path, ["forge_run"])
    listed = conn |> authed() |> get("/connector/tools") |> json_response(200)
    assert "forge_run" in listed["tools"]

    # Run now, and refused only by its own argument check.
    response =
      conn |> authed() |> post("/connector/tools/run", %{"tool" => "forge_run", "args" => %{}})

    assert json_response(response, 422)["error"] =~ "spec"

    response =
      conn |> authed() |> post("/connector/tools/run", %{"tool" => "dispatch", "args" => %{}})

    assert json_response(response, 403)
  end

  test "the surface does not exist when no token file is configured", %{conn: conn} do
    Application.put_env(:cosmo_host, CosmoHost.ConnectorSurface,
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

  test "the read tools are enumerable with the token", %{conn: conn} do
    conn =
      conn
      |> put_req_header("authorization", "Bearer " <> @token)
      |> get("/connector/tools")

    body = json_response(conn, 200)
    assert body["surface"] == "omega-host-connector/1.0.0"
    assert "qua_supply_chain_check" in body["tools"]
    assert "skill_read" in body["tools"]
    refute "qua_gates_run" in body["tools"]
    refute "forge_run" in body["tools"]
    refute "dispatch" in body["tools"]
  end

  test "sensitive reads are refused until opted in", %{conn: conn, token_path: path} do
    listed = conn |> authed() |> get("/connector/tools") |> json_response(200)

    for tool <- CosmoHost.KeptTools.sensitive_tools() do
      refute tool in listed["tools"]

      response =
        conn |> authed() |> post("/connector/tools/run", %{"tool" => tool, "args" => %{}})

      assert json_response(response, 403)["error"] =~ "allowlist"
    end

    # A receipt's detail can hold memory notes and journals.
    assert "lead_receipt_check" in CosmoHost.KeptTools.sensitive_tools()
    assert "qua_secret_scan" in CosmoHost.KeptTools.sensitive_tools()

    allow(path, ["qua_secret_scan"])

    body =
      conn
      |> authed()
      |> post("/connector/tools/run", %{"tool" => "qua_secret_scan", "args" => %{}})
      |> json_response(200)

    assert body["result"]["tool"] == "qua_secret_scan"
  end

  test "a kept tool runs through the surface", %{conn: conn} do
    conn =
      conn
      |> put_req_header("authorization", "Bearer " <> @token)
      |> post("/connector/tools/run", %{"tool" => "qua_supply_chain_check", "args" => %{}})

    body = json_response(conn, 200)
    assert body["ok"] == true
    assert body["result"]["tool"] == "qua_supply_chain_check"
  end

  test "dispatch with em-dash task text answers enveloped JSON, never the crash page", %{
    conn: conn,
    token_path: path
  } do
    allow(path, ["dispatch"])
    # Live-surface regression (plane-tracking-system W4 finisher,
    # 2026-12-24 ~15:23 AEDT, receipts/w4/run-004-finisher.md):
    # before the W4 xmerl root fix, this exact shape — a dispatch
    # whose task text carries em dashes — returned the connector
    # endpoint's HTML "unhandled exit at POST /connector/tools/run"
    # crash page, while the ASCII retry originated dsp-076e3a6a5ea4
    # successfully. In the test env the ledger is disabled, so the
    # expected answer is the enveloped 422 — JSON, enveloped, and
    # above all not a crash.
    conn =
      conn
      |> put_req_header("authorization", "Bearer " <> @token)
      |> post("/connector/tools/run", %{
        "tool" => "dispatch",
        "args" => %{
          "seat" => "ember",
          "task" => "live-surface probe — café, l’étape …",
          "idempotency_key" => "w4-live-repro"
        }
      })

    body = json_response(conn, 422)
    assert body["ok"] == false
    assert body["tool"] == "dispatch"
    assert body["error"] =~ "ledger disabled"
    assert body["xml"] =~ ~s(<event class="dispatch")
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
