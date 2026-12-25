defmodule CosmoHostWeb.OpsControllerTest do
  use CosmoHostWeb.ConnCase, async: false

  @token "test-operator-token-not-a-real-secret"

  setup do
    path =
      Path.join(
        System.tmp_dir!(),
        "cosmo-operator-token-ops-#{System.unique_integer([:positive])}"
      )

    File.write!(path, @token <> "\n")
    File.chmod!(path, 0o600)
    surface = Application.get_env(:cosmo_host, CosmoHost.OperatorSurface, [])
    ledger = Application.get_env(:cosmo_host, CosmoHost.Continuum.Ledger)
    Application.put_env(:cosmo_host, CosmoHost.OperatorSurface, token_path: path)

    on_exit(fn ->
      Application.put_env(:cosmo_host, CosmoHost.OperatorSurface, surface)
      Application.put_env(:cosmo_host, CosmoHost.Continuum.Ledger, ledger)
      File.rm(path)
    end)

    :ok
  end

  test "is ready when what is enabled answers, without a token", %{conn: conn} do
    assert %{
             "ready" => true,
             "checks" => %{
               "agent_supervisor" => "ok",
               "ledger" => "disabled",
               "nats_flow" => "disabled",
               "connections" => "disabled"
             }
           } = conn |> get("/ready") |> json_response(200)
  end

  test "answers 503 with status words only when the ledger is down", %{conn: conn} do
    Application.put_env(:cosmo_host, CosmoHost.Continuum.Ledger,
      enabled: true,
      password_path: "/nonexistent/cosmo-ledger-password"
    )

    conn = get(conn, "/ready")

    assert %{"ready" => false, "checks" => %{"ledger" => "down"}} = json_response(conn, 503)
    refute conn.resp_body =~ "nonexistent"
  end

  test "a flood of requests is answered from one recent set of checks", %{conn: conn} do
    previous = Application.get_env(:cosmo_host, :readiness_ttl_ms)
    on_exit(fn -> Application.put_env(:cosmo_host, :readiness_ttl_ms, previous) end)

    assert conn |> get("/ready") |> json_response(200)

    Application.put_env(:cosmo_host, :readiness_ttl_ms, 60_000)

    Application.put_env(:cosmo_host, CosmoHost.Continuum.Ledger,
      enabled: true,
      password_path: "/nonexistent/cosmo-ledger-password"
    )

    assert conn |> get("/ready") |> json_response(200)

    Application.put_env(:cosmo_host, :readiness_ttl_ms, 0)
    assert conn |> get("/ready") |> json_response(503)
  end

  test "metrics need the operator token", %{conn: conn} do
    assert conn |> get("/metrics") |> response(401)
  end

  test "metrics count the agent telemetry events", %{conn: conn} do
    reason = "test_reason_#{System.unique_integer([:positive])}"

    for _ <- 1..2 do
      :telemetry.execute([:cosmo, :agent, :turn, :stop], %{duration: 1}, %{reason: reason})
    end

    :telemetry.execute([:cosmo, :agent, :tool, :stop], %{duration: 1}, %{ok: false})
    :telemetry.execute([:cosmo, :agent, :model, :stop], %{duration: 1}, %{outcome: :timeout})
    :telemetry.execute([:cosmo, :agent, :model, :stop], %{duration: 1}, %{outcome: "a\"b\n"})

    body =
      conn
      |> put_req_header("authorization", "Bearer " <> @token)
      |> put_req_header("accept", "text/plain;version=0.0.4")
      |> get("/metrics")
      |> response(200)

    assert body =~ ~s(cosmo_agent_turns_total{reason="#{reason}"} 2\n)
    assert body =~ ~r/^cosmo_agent_tool_calls_total\{outcome="error"\} \d+$/m
    assert body =~ ~r/^cosmo_agent_model_requests_total\{outcome="timeout"\} \d+$/m
    assert body =~ ~r/^cosmo_agent_model_requests_total\{outcome="other"\} \d+$/m
    refute body =~ ~s(a"b)
    assert body =~ ~r/^cosmo_agent_sessions_running \d+$/m
    assert body =~ ~r/^cosmo_beam_memory_bytes \d+$/m
    assert body =~ ~r/^cosmo_beam_processes \d+$/m
    # The ledger is off in tests: no invented value.
    refute body =~ ~r/^cosmo_dispatch_in_flight /m
  end
end
