defmodule CosmoHost.StateWritesTest do
  @moduledoc """
  Cosmo tool re-port Wave 2 — the ELIXIR session/state writes:
  the 9 restored tools are registered/served, the
  approval-required tools refuse without approval, and the
  per-tool behavioural checks from the wave's proof standard run
  here (the cron round trip against the real scheduler, the
  Ultrathink CLI writes against a fixture CLI, the substrate
  response parsing against fixture MCP bodies, and the
  data-plane health shape). Live round trips against the real
  Substrate / Ultrathink gateways are recorded in the wave
  record, not in this suite — CI has neither server.
  """
  use ExUnit.Case, async: false

  alias CosmoHost.Agent
  alias CosmoHost.Agent.{Graph, Journal, Scheduler}
  alias CosmoHost.Agent.Provider.Scripted
  alias CosmoHost.Connections.Substrate
  alias CosmoHost.KeptTools
  alias CosmoHost.StateWrites

  @state_writes ~w(cron_job_create cron_job_remove ult_track_complete ult_session_mark
                   substrate_graph_claim substrate_graph_release substrate_graph_complete
                   substrate_graph_heartbeat infra_db_health)

  @approval_required ~w(cron_job_create cron_job_remove ult_track_complete ult_session_mark
                        substrate_graph_claim substrate_graph_release substrate_graph_complete)

  defp run_ok(tool, args) do
    assert {:ok, envelope} = KeptTools.run(tool, args)
    envelope["result"]
  end

  defp run_error(tool, args) do
    assert {:error, envelope} = KeptTools.run(tool, args)
    envelope["error"]
  end

  # ------------------------------------------------------------------
  # Registration

  test "all 9 state-write tools are registered in the served roster" do
    for tool <- @state_writes do
      assert tool in KeptTools.tools(), "#{tool} missing from the served roster"
    end

    assert length(KeptTools.tools()) == 104

    for tool <- @approval_required do
      assert tool in KeptTools.approval_required_tools(), "#{tool} must be approval-required"
    end

    refute "substrate_graph_heartbeat" in KeptTools.approval_required_tools()
    refute "infra_db_health" in KeptTools.approval_required_tools()
    assert "infra_db_health" in KeptTools.sensitive_tools()
  end

  test "approval-required state writes refuse without approval" do
    args = %{
      "cron_job_create" => %{"prompt" => "probe", "session" => "agt-none"},
      "cron_job_remove" => %{"job_id" => "sch-none"},
      "ult_track_complete" => %{"state" => "sessions/none.json"},
      "ult_session_mark" => %{"state" => "sessions/none.json", "mark" => "synced"},
      "substrate_graph_claim" => %{"graph_id" => "g", "node_id" => "n", "session_id" => "s"},
      "substrate_graph_release" => %{"graph_id" => "g", "node_id" => "n", "lease_id" => "l"},
      "substrate_graph_complete" => %{"graph_id" => "g", "node_id" => "n", "lease_id" => "l"}
    }

    for tool <- @approval_required do
      error = run_error(tool, args[tool])
      assert error =~ "approval_required: #{tool} requires approval"
    end
  end

  # ------------------------------------------------------------------
  # Cron — round trip over the real scheduler

  setup do
    reply = {:ok, %{stop: "end", text: "ok", calls: [], usage: nil}}
    start_supervised!({Scripted, List.duplicate(reply, 50)})

    {:ok, session} =
      Agent.open_session(
        provider: Scripted,
        tools: [],
        journal: Journal.Memory,
        graph: Graph.Memory
      )

    on_exit(fn ->
      {:ok, schedules} = Scheduler.list(session)
      Enum.each(schedules, &Scheduler.remove(&1["id"]))
    end)

    %{session: session}
  end

  test "cron round trip: create appears in cron_jobs_list, remove drops it", %{
    session: session
  } do
    created =
      run_ok("cron_job_create", %{
        "approved" => true,
        "kind" => "session_heartbeat",
        "session" => session,
        "prompt" => "wave2 cron round-trip probe",
        "interval_seconds" => 3600
      })

    assert created["kind"] == "session_heartbeat"
    assert created["interval_seconds"] == 3600
    job_id = created["created"]
    assert is_binary(job_id)

    listed = run_ok("cron_jobs_list", %{})
    assert Enum.any?(listed["jobs"], &(&1["name"] == "agent-schedule " <> job_id))

    removed = run_ok("cron_job_remove", %{"approved" => true, "job_id" => job_id})
    assert removed == %{"removed" => job_id, "kind" => "session_heartbeat"}

    listed_after = run_ok("cron_jobs_list", %{})
    refute Enum.any?(listed_after["jobs"], &(&1["name"] == "agent-schedule " <> job_id))

    error = run_error("cron_job_remove", %{"approved" => true, "job_id" => job_id})
    assert error =~ "no cron job: '#{job_id}'"
  end

  test "cron_job_create: one-shot prompt job at due_at", %{session: session} do
    due = System.os_time(:second) + 86_400

    created =
      run_ok("cron_job_create", %{
        "approved" => true,
        "session" => session,
        "prompt" => "wave2 one-shot probe",
        "due_at" => due
      })

    assert created["kind"] == "prompt"
    assert created["due_at"] == due
    assert created["interval_seconds"] == nil

    assert {:ok, _} =
             StateWrites.cron_remove(%{"job_id" => created["created"]})
  end

  test "cron_job_remove refuses an internal (non-cron) schedule", %{session: session} do
    {:ok, internal} =
      Scheduler.add(session, {:every, 3_600_000}, "internal probe", tag: "goals")

    error = run_error("cron_job_remove", %{"approved" => true, "job_id" => internal["id"]})
    assert error =~ "is not a cron job"

    {:ok, schedules} = Scheduler.list(session)
    assert Enum.any?(schedules, &(&1["id"] == internal["id"]))
    assert :ok = Scheduler.remove(internal["id"])
  end

  test "cron_job_create refuses due_at combined with interval_seconds", %{session: session} do
    assert {:error, error} =
             StateWrites.cron_create(%{
               "prompt" => "x",
               "session" => session,
               "due_at" => 1_900_000_000,
               "interval_seconds" => 3600
             })

    assert error =~ "due_at cannot be combined with interval_seconds"
  end

  test "cron_job_create validation is structured" do
    assert {:error, "unsupported cron kind" <> _} =
             StateWrites.cron_create(%{"kind" => "bogus", "prompt" => "x", "session" => "s"})

    assert {:error, desk} =
             StateWrites.cron_create(%{"kind" => "desk_lead_pass", "prompt" => "x"})

    assert desk =~ "no driver in this host's scheduler"

    assert {:error, "prompt must be a non-empty string"} =
             StateWrites.cron_create(%{"session" => "s"})

    assert {:error, missing} = StateWrites.cron_create(%{"prompt" => "x"})
    assert missing =~ "named agent session"

    assert {:error, "a session_heartbeat job needs a positive interval_seconds"} =
             StateWrites.cron_create(%{
               "kind" => "session_heartbeat",
               "prompt" => "x",
               "session" => "s"
             })

    assert {:error, "interval_seconds must be a positive number or omitted"} =
             StateWrites.cron_create(%{
               "prompt" => "x",
               "session" => "s",
               "interval_seconds" => 0
             })

    assert {:error, "due_at must be a number (unix seconds)"} =
             StateWrites.cron_create(%{"prompt" => "x", "session" => "s", "due_at" => "soon"})

    assert {:error, "a prompt job does not take intake_path"} =
             StateWrites.cron_create(%{"prompt" => "x", "session" => "s", "intake_path" => "p"})

    assert {:error, unknown} =
             StateWrites.cron_create(%{
               "prompt" => "x",
               "session" => "agt-does-not-exist",
               "interval_seconds" => 3600
             })

    assert unknown =~ "cron_job_create:"

    assert {:error, "job_id must be a non-empty string"} = StateWrites.cron_remove(%{})
  end

  # ------------------------------------------------------------------
  # Ultrathink — the gateway CLI writes (fixture CLI)

  setup do
    uniq = System.unique_integer([:positive])
    dir = Path.join(System.tmp_dir!(), "cosmo-state-writes-#{uniq}")
    File.mkdir_p!(dir)
    log = Path.join(dir, "argv.log")
    cli = Path.join(dir, "fake-ultrathink-mcp")

    File.write!(cli, """
    #!/bin/sh
    printf '%s\\n' "$@" >> #{log}
    echo "fake gateway output"
    """)

    File.chmod!(cli, 0o755)
    # The CLI runs as the configured gateway user via sudo, so
    # the fixture dir and log must be writable by that user.
    File.write!(log, "")
    File.chmod!(log, 0o666)
    File.chmod!(dir, 0o777)

    previous = Application.get_env(:cosmo_host, CosmoHost.Connections)

    Application.put_env(:cosmo_host, CosmoHost.Connections,
      ultrathink_cli: cli,
      ultrathink_user: System.get_env("USER") || "administrator"
    )

    on_exit(fn ->
      if previous,
        do: Application.put_env(:cosmo_host, CosmoHost.Connections, previous),
        else: Application.delete_env(:cosmo_host, CosmoHost.Connections)
    end)

    on_exit(fn -> File.rm_rf!(dir) end)

    %{log: log}
  end

  test "ult_session_mark runs the gateway CLI verb with the mark", %{log: log} do
    result =
      run_ok("ult_session_mark", %{
        "approved" => true,
        "state" => "sessions/abc.json",
        "mark" => "kicked-off"
      })

    assert result["mark"] == "kicked-off"
    assert result["output"] =~ "fake gateway output"
    argv = File.read!(log)
    assert argv =~ "session\nmark\n--state\nsessions/abc.json\nkicked-off\n"
  end

  test "ult_track_complete runs the gateway CLI verb", %{log: log} do
    result =
      run_ok("ult_track_complete", %{"approved" => true, "state" => "sessions/abc.json"})

    assert result["state"] == "sessions/abc.json"
    assert File.read!(log) =~ "track\ncomplete\n--state\nsessions/abc.json\n"
  end

  test "ult validation is structured" do
    assert {:error, "state must be a session state path"} = StateWrites.ult_session_mark(%{})
    assert {:error, "state must be a session state path"} = StateWrites.ult_track_complete(%{})

    assert {:error, "mark must be kicked-off or synced"} =
             StateWrites.ult_session_mark(%{"state" => "s.json", "mark" => "bogus"})

    assert {:error, "state must be a session state path" <> _} =
             StateWrites.ult_session_mark(%{"state" => "-rf.json", "mark" => "synced"})

    assert {:error, "state must be a session state path" <> _} =
             StateWrites.ult_track_complete(%{"state" => "sessions/no-extension"})
  end

  # ------------------------------------------------------------------
  # Substrate — validation + response parsing (fixtures)

  test "substrate graph validation is structured" do
    assert {:error, "graph_id must be a non-empty string"} = StateWrites.graph_claim(%{})

    assert {:error, "session_id must be a non-empty string"} =
             StateWrites.graph_claim(%{"graph_id" => "g", "node_id" => "n"})

    assert {:error, "lease_id must be a non-empty string"} =
             StateWrites.graph_release(%{"graph_id" => "g", "node_id" => "n"})

    assert {:error, "lease_id must be a non-empty string"} =
             StateWrites.graph_complete(%{"graph_id" => "g", "node_id" => "n", "lease_id" => ""})

    assert {:error, "lease_id must be a non-empty string"} =
             StateWrites.graph_heartbeat(%{"graph_id" => "g", "node_id" => "n"})

    assert {:error, "ttl_seconds must be an integer"} =
             StateWrites.graph_claim(%{
               "graph_id" => "g",
               "node_id" => "n",
               "session_id" => "s",
               "ttl_seconds" => "3600"
             })
  end

  test "substrate parse_call decodes a lease result (JSON text and SSE)" do
    body =
      Jason.encode!(%{
        "jsonrpc" => "2.0",
        "id" => 1,
        "result" => %{
          "content" => [
            %{
              "type" => "text",
              "text" => Jason.encode!(%{"lease_id" => "lease-1", "expires_at" => 123})
            }
          ]
        }
      })

    assert {:ok, %{"lease_id" => "lease-1", "expires_at" => 123}} =
             Substrate.parse_call("graph_claim", body)

    sse = "event: message\ndata: " <> body <> "\n\n"
    assert {:ok, %{"lease_id" => "lease-1"}} = Substrate.parse_call("graph_claim", sse)
  end

  test "substrate parse_call surfaces server errors verbatim-shaped" do
    body =
      Jason.encode!(%{
        "jsonrpc" => "2.0",
        "id" => 1,
        "result" => %{
          "isError" => true,
          "content" => [%{"type" => "text", "text" => "unheld: no lease held"}]
        }
      })

    assert {:error, error} = Substrate.parse_call("graph_heartbeat", body)
    assert error =~ "unheld: no lease held"

    rpc_error =
      Jason.encode!(%{"jsonrpc" => "2.0", "id" => 1, "error" => %{"message" => "boom"}})

    assert {:error, _} = Substrate.parse_call("graph_claim", rpc_error)
    assert {:error, _} = Substrate.parse_call("graph_claim", "not json at all")
  end

  # ------------------------------------------------------------------
  # Infra — data-plane health shape

  test "infra_db_health returns the Python summary/checks shape" do
    result = run_ok("infra_db_health", %{})

    assert %{"databend" => databend, "jetstream" => jetstream} = result["summary"]
    assert is_binary(databend)
    assert is_binary(jetstream)
    assert %{"ok" => db_ok} = result["checks"]["databend"]
    assert is_boolean(db_ok)
    assert %{"ok" => js_ok, "stream" => "CONTINUUM_MACHINES"} = result["checks"]["jetstream"]
    assert is_boolean(js_ok)
  end
end
