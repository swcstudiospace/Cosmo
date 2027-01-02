defmodule CosmoHostWeb.OpsControllerTest do
  use CosmoHostWeb.ConnCase, async: false

  @token "test-operator-token-not-a-real-secret"

  alias CosmoHost.Agent
  alias CosmoHost.Agent.{Graph, Journal, Warden}
  alias CosmoHost.Agent.Provider.Scripted

  defp metrics(conn) do
    conn
    |> recycle()
    |> put_req_header("authorization", "Bearer " <> @token)
    |> put_req_header("accept", "text/plain;version=0.0.4")
    |> get("/metrics")
    |> response(200)
  end

  defp attention_counts(conn) do
    ~r/^cosmo_agent_sessions_attention\{kind="(\w+)"\} (\d+)$/m
    |> Regex.scan(metrics(conn))
    |> Map.new(fn [_, kind, n] -> {kind, String.to_integer(n)} end)
  end

  # The scrape waits 2 s for the attention count and else reports the last
  # one; on a slow runner that last count can predate the change under test.
  # Wait for a completed count first, so the value read is a fresh one.
  defp fresh_attention_counts(conn) do
    _ = GenServer.call(CosmoHost.Metrics, :attention, 30_000)
    _ = GenServer.call(CosmoHost.Metrics, :attention, 30_000)
    attention_counts(conn)
  end

  # A journal whose listing answers only when the test releases it.
  defmodule SlowListing do
    def sessions do
      send(Application.fetch_env!(:cosmo_host, :slow_listing_test), {:listing, self()})

      receive do
        :release -> {:ok, []}
      end
    end

    def load(_id), do: {:ok, []}
  end

  # Kills the session once, as it opens a turn.
  defmodule CrashOnce do
    @moduledoc false
    @behaviour CosmoHost.Agent.Graph

    def open_turn(session_id, n, title, owner) do
      if Application.get_env(:cosmo_host, :ops_crash_once) do
        Application.delete_env(:cosmo_host, :ops_crash_once)
        Process.exit(self(), :kill)
      end

      Graph.Memory.open_turn(session_id, n, title, owner)
    end

    defdelegate gate(node_id, question), to: Graph.Memory
    defdelegate answer_gate(node_id, decision), to: Graph.Memory
    defdelegate land(node_id, entries), to: Graph.Memory
    defdelegate hold(node_id, reason), to: Graph.Memory
    defdelegate resume(node_id), to: Graph.Memory
  end

  defp watch_session_events do
    handler = "ops-test-#{System.unique_integer([:positive])}"
    test = self()

    :ok =
      :telemetry.attach(
        handler,
        [:cosmo_host, :agent, :session],
        fn _, _, meta, _ -> send(test, {:session_event, meta}) end,
        nil
      )

    on_exit(fn -> :telemetry.detach(handler) end)
  end

  defp put_env_for_test(key, value) do
    previous = Application.fetch_env(:cosmo_host, key)
    Application.put_env(:cosmo_host, key, value)

    on_exit(fn ->
      case previous do
        {:ok, old} -> Application.put_env(:cosmo_host, key, old)
        :error -> Application.delete_env(:cosmo_host, key)
      end
    end)
  end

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
    # Any non-blank file will do as the provider's bridge token.
    bridge = System.get_env("OMEGA_BRIDGE_TOKEN_PATH")
    System.put_env("OMEGA_BRIDGE_TOKEN_PATH", path)

    on_exit(fn ->
      if bridge,
        do: System.put_env("OMEGA_BRIDGE_TOKEN_PATH", bridge),
        else: System.delete_env("OMEGA_BRIDGE_TOKEN_PATH")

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
               "journal" => "disabled",
               "turn_core" => "ok",
               "provider" => "ok",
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

  test "answers 503 when the journal cannot be written", %{conn: conn} do
    file = Path.join(System.tmp_dir!(), "cosmo-not-a-dir-#{System.unique_integer([:positive])}")
    File.write!(file, "")
    on_exit(fn -> File.rm(file) end)

    put_env_for_test(:agent_journal, CosmoHost.Agent.Journal.Tee)
    put_env_for_test(:agent_journal_dir, Path.join(file, "journal"))

    assert %{"ready" => false, "checks" => %{"journal" => "down"}} =
             conn |> get("/ready") |> json_response(503)
  end

  test "answers 503 when no turn core starts", %{conn: conn} do
    put_env_for_test(:agent_core_binary, "/nonexistent/cosmo_turn_port")
    put_env_for_test(:agent_core_fallback, nil)

    assert %{"checks" => %{"turn_core" => "down"}} =
             conn |> get("/ready") |> json_response(503)
  end

  test "metrics count the sessions that need someone", %{conn: conn} do
    before = fresh_attention_counts(conn)

    start_supervised!({Scripted, [{:error, {:capacity, "busy"}}]})
    watch_session_events()

    opts = [provider: Scripted, tools: [], journal: Journal.Memory, graph: Graph.Memory]
    {:ok, held} = Agent.open_session(opts ++ [backoff_ms: {60_000, 60_000}])
    {:ok, _} = Agent.submit(held, "go")
    assert_receive {:session_event, %{session: ^held, event: :held}}, 5_000

    {:ok, dead} = Agent.open_session(opts)
    :ok = GenServer.stop(Agent.whereis(dead))
    :ok = Warden.record(Journal.Memory, dead, "gave_up")

    during = fresh_attention_counts(conn)
    assert during["held"] == before["held"] + 1
    assert during["given_up"] == before["given_up"] + 1

    :ok = GenServer.stop(Agent.whereis(held))
    assert fresh_attention_counts(conn)["held"] == before["held"]
  end

  test "metrics serve the last session count while a listing is slow", %{conn: conn} do
    before = attention_counts(conn)
    assert map_size(before) > 0

    put_env_for_test(:slow_listing_test, self())
    put_env_for_test(:agent_journal, SlowListing)

    assert attention_counts(conn) == before
    assert_receive {:listing, task}
    send(task, :release)
  end

  test "metrics see a stopped session given up since the last scrape", %{conn: conn} do
    {:ok, id} = Agent.open_session(tools: [], journal: Journal.Memory, graph: Graph.Memory)
    put_env_for_test(:agent_journal, Journal.Memory)
    :ok = GenServer.stop(Agent.whereis(id))
    before = fresh_attention_counts(conn)

    :ok = Warden.record(Journal.Memory, id, "gave_up")
    CosmoHost.Agent.Session.emit(id, :gave_up, "crash loop")

    assert fresh_attention_counts(conn)["given_up"] == before["given_up"] + 1
  end

  test "metrics count a session crash", %{conn: conn} do
    count = fn ->
      case Regex.run(
             ~r/^cosmo_agent_session_events_total\{event="revive_failed"\} (\d+)$/m,
             metrics(conn)
           ) do
        [_, n] -> String.to_integer(n)
        nil -> 0
      end
    end

    before = count.()

    start_supervised!({Scripted, [{:ok, %{stop: "end", text: "ok", calls: [], usage: nil}}]})
    watch_session_events()
    put_env_for_test(:ops_crash_once, true)

    opts = [provider: Scripted, tools: [], journal: Journal.Memory, graph: CrashOnce]
    {:ok, id} = Agent.open_session(opts)
    :ok = Agent.subscribe(id)
    {:ok, _} = Agent.submit(id, "go")

    assert_receive {:session_event, %{session: ^id, event: :revive_failed}}, 5_000
    assert_receive {:agent_event, ^id, %{"kind" => "turn_end"}}, 5_000
    assert count.() == before + 1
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

    body = metrics(conn)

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
