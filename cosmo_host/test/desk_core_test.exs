defmodule CosmoHost.DeskCoreTest do
  @moduledoc """
  Cosmo tool re-port Wave 1 — the ELIXIR desk core: the 18
  restored tools are registered/served, the approval-required
  tools refuse without approval, and the per-tool behavioural
  checks from the wave's proof standard run here (intake claim +
  ack, illegal graph transitions refused, receipt approve
  stamping a receipt the kept read's validation shape accepts).
  """
  use ExUnit.Case, async: false

  alias CosmoHost.DeskCore
  alias CosmoHost.KeptTools

  @desk_core ~w(lead_docs_search lead_ownership_resolve lead_event_emit lead_render_prompt
                lead_intake_next lead_intake_ack lead_graph_register lead_graph_state
                lead_bus_start lead_bus_wait sys_index_query sys_events_query sys_cache
                sys_contract_propose sys_design_artifact_get qua_receipt_approve
                qua_contract_ack qua_contract_ack_status)

  @approval_required ~w(lead_event_emit lead_intake_next lead_intake_ack lead_graph_register
                        lead_graph_state lead_bus_start sys_cache sys_contract_propose
                        qua_receipt_approve qua_contract_ack)

  # The full approval-required set across the restored waves
  # (Wave 1's ten plus Wave 2's seven plus Wave 3's checkpoint,
  # plus Storefront W3's store_listing_submit),
  # pinned exactly (review
  # F-4 on PR #337: a subset assertion would let an
  # approval-required regression through).
  @approval_required_all @approval_required ++
                           ~w(cron_job_create cron_job_remove ult_track_complete
                              ult_session_mark substrate_graph_claim substrate_graph_release
                              substrate_graph_complete) ++
                           ~w(checkpoint) ++
                           ~w(book_fulfil_submit) ++
                           ~w(store_listing_submit) ++
                           ~w(agentos_fs_write agentos_fs_move agentos_fs_remove agentos_exec) ++
                           ~w(actor_state_put actor_state_delete) ++
                           ~w(mcp_call dap_stop) ++
                           ~w(web_vercel_promote web_vercel_rollback infra_railway_redeploy) ++
                           ~w(skill_manage manage_skill harness_upsert harness_delete
                              harness_refine harness_rollback) ++
                           ~w(mcp_tools a2a_send app_tools_load) ++
                           ~w(tool_call)

  setup do
    uniq = System.unique_integer([:positive])
    desk_root = Path.join(System.tmp_dir!(), "cosmo-desk-core-#{uniq}")
    docs_root = Path.join(desk_root, "docs")
    File.mkdir_p!(docs_root)

    File.write!(Path.join(docs_root, "guide.md"), """
    # Desk guide

    The desk core keeps the desk core honest. Desk core, desk core.
    Nothing else lives here.
    """)

    ownership =
      Path.join(desk_root, "ownership.yaml")

    File.write!(ownership, """
    - pattern: "lib/**"
      owner: omega-host
    - pattern: "lib/cosmo_host/kept_tools.ex"
      owner: desk-team
    - pattern: "docs/**"
      owner: writers
    """)

    previous = %{
      desk_root: Application.get_env(:cosmo_host, :desk_root),
      desk_docs_root: Application.get_env(:cosmo_host, :desk_docs_root),
      desk_ownership_path: Application.get_env(:cosmo_host, :desk_ownership_path)
    }

    Application.put_env(:cosmo_host, :desk_root, desk_root)
    Application.put_env(:cosmo_host, :desk_docs_root, docs_root)
    Application.put_env(:cosmo_host, :desk_ownership_path, ownership)

    on_exit(fn ->
      for {key, value} <- previous do
        if value,
          do: Application.put_env(:cosmo_host, key, value),
          else: Application.delete_env(:cosmo_host, key)
      end

      File.rm_rf!(desk_root)
    end)

    {:ok, desk_root: desk_root}
  end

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

  test "all 18 desk-core tools are registered in the served roster" do
    for tool <- @desk_core do
      assert tool in KeptTools.tools(), "#{tool} missing from the served roster"
    end

    assert length(KeptTools.tools()) == 137

    assert Enum.sort(KeptTools.approval_required_tools()) ==
             Enum.sort(@approval_required_all)
  end

  # ------------------------------------------------------------------
  # Approval gate: every approval-required tool refuses without
  # approval, with a structured error, and does nothing.

  test "approval-required tools refuse without approval and change nothing" do
    args = %{
      "lead_event_emit" => %{"kind" => "probe"},
      "lead_intake_next" => %{},
      "lead_intake_ack" => %{"intake_id" => "in-x", "status" => "accepted"},
      "lead_graph_register" => %{"graph_id" => "g1", "repo" => "Cosmo"},
      "lead_graph_state" => %{"graph_id" => "g1", "node_id" => "n1", "action" => "claim"},
      "lead_bus_start" => %{"runtime" => "desk", "goal" => "probe"},
      "sys_cache" => %{"action" => "set", "key" => "k", "value" => "v"},
      "sys_contract_propose" => %{
        "surface" => "contracts/x.ex",
        "body" => "b",
        "version" => "1",
        "summary" => "s",
        "breaking" => false,
        "consumers_required" => ["omega-host"]
      },
      "qua_receipt_approve" => %{"receipt_path" => "receipts/x.json"},
      "qua_contract_ack" => %{"change_id" => "ct-x", "ack" => true, "note" => "ok"}
    }

    for tool <- @approval_required do
      error = run_error(tool, args[tool])
      assert error =~ "approval_required", "#{tool} did not refuse with approval_required"
    end

    # Nothing was done: no events, no cache entry, no ack recorded.
    assert run_ok("sys_events_query", %{})["count"] == 0
    assert run_ok("qua_contract_ack_status", %{"change_id" => "ct-x"})["acknowledged"] == []
  end

  # ------------------------------------------------------------------
  # Behavioural check (i): intake claim actually claims; ack acks.

  test "lead_intake_next claims the oldest open order and lead_intake_ack acks it" do
    {:ok, first} = DeskCore.submit_intake("first order", "local")
    {:ok, second} = DeskCore.submit_intake("second order", "local")

    claimed = run_ok("lead_intake_next", %{"approved" => true})
    assert claimed["work_order"]["intake_id"] == first["intake_id"]
    assert claimed["work_order"]["status"] == "in_progress"
    assert claimed["work_order"]["by"] == "omega-host"
    assert claimed["queue"]["in_progress"] == 1
    assert claimed["queue"]["open"] == 1

    claimed2 = run_ok("lead_intake_next", %{"approved" => true})
    assert claimed2["work_order"]["intake_id"] == second["intake_id"]

    empty = run_ok("lead_intake_next", %{"approved" => true})
    assert empty["work_order"] == nil

    acked =
      run_ok("lead_intake_ack", %{
        "approved" => true,
        "intake_id" => first["intake_id"],
        "status" => "done",
        "graph_id" => "g-1"
      })

    assert acked["ok"] == true
    assert acked["intake"]["status"] == "done"
    assert acked["intake"]["graph_id"] == "g-1"
    assert acked["notify"]["delivered"] == false

    assert run_error("lead_intake_ack", %{
             "approved" => true,
             "intake_id" => "in-missing",
             "status" => "done"
           }) =~ "not_found"

    assert run_error("lead_intake_ack", %{
             "approved" => true,
             "intake_id" => second["intake_id"],
             "status" => "bogus"
           }) =~ "status must be one of"
  end

  # ------------------------------------------------------------------
  # Behavioural check (ii): illegal graph transitions are refused.

  test "lead_graph_state refuses illegal transitions and honours the lease" do
    registered =
      run_ok("lead_graph_register", %{
        "approved" => true,
        "graph_id" => "g-w1",
        "repo" => "Cosmo",
        "nodes" => [%{"node_id" => "n1"}, %{"node_id" => "n2"}]
      })

    assert registered["graph"]["nodes"]["n1"]["state"] == "open"

    # complete an open node: illegal
    assert run_error("lead_graph_state", %{
             "approved" => true,
             "graph_id" => "g-w1",
             "node_id" => "n1",
             "action" => "complete",
             "lease_id" => "lease-x"
           }) =~ "illegal_transition"

    claimed =
      run_ok("lead_graph_state", %{
        "approved" => true,
        "graph_id" => "g-w1",
        "node_id" => "n1",
        "action" => "claim"
      })

    assert claimed["state"] == "claimed"
    lease = claimed["lease_id"]
    assert is_binary(lease)

    # claim a claimed node: illegal
    assert run_error("lead_graph_state", %{
             "approved" => true,
             "graph_id" => "g-w1",
             "node_id" => "n1",
             "action" => "claim"
           }) =~ "illegal_transition"

    # complete without the lease, then with the wrong lease
    assert run_error("lead_graph_state", %{
             "approved" => true,
             "graph_id" => "g-w1",
             "node_id" => "n1",
             "action" => "complete"
           }) =~ "lease_id is required"

    assert run_error("lead_graph_state", %{
             "approved" => true,
             "graph_id" => "g-w1",
             "node_id" => "n1",
             "action" => "complete",
             "lease_id" => "lease-wrong"
           }) =~ "lease_mismatch"

    # release with the lease returns the node to open; claim and
    # complete then succeed; a completed node refuses claim.
    released =
      run_ok("lead_graph_state", %{
        "approved" => true,
        "graph_id" => "g-w1",
        "node_id" => "n1",
        "action" => "release",
        "lease_id" => lease
      })

    assert released["state"] == "open"

    claimed =
      run_ok("lead_graph_state", %{
        "approved" => true,
        "graph_id" => "g-w1",
        "node_id" => "n1",
        "action" => "claim"
      })

    completed =
      run_ok("lead_graph_state", %{
        "approved" => true,
        "graph_id" => "g-w1",
        "node_id" => "n1",
        "action" => "complete",
        "lease_id" => claimed["lease_id"],
        "note" => "done in test"
      })

    assert completed["state"] == "completed"

    assert run_error("lead_graph_state", %{
             "approved" => true,
             "graph_id" => "g-w1",
             "node_id" => "n1",
             "action" => "claim"
           }) =~ "illegal_transition"

    assert run_error("lead_graph_state", %{
             "approved" => true,
             "graph_id" => "g-missing",
             "node_id" => "n1",
             "action" => "claim"
           }) =~ "not_found"
  end

  # ------------------------------------------------------------------
  # Behavioural check (iii): receipt approve stamps a receipt the
  # kept read's validation shape accepts, and names its ledger ref.

  test "qua_receipt_approve stamps and writes a receipt; self-approval refused" do
    repo_root = Path.dirname(File.cwd!())
    uniq = System.unique_integer([:positive])
    rel = "tmp-w1-receipts-#{uniq}/receipt.json"
    target = Path.join(repo_root, rel)
    File.mkdir_p!(Path.dirname(target))
    on_exit(fn -> File.rm_rf!(Path.dirname(target)) end)

    receipt_id = "w1-approval-#{uniq}"

    File.write!(
      target,
      Jason.encode!(%{
        "receipt_id" => receipt_id,
        "bot" => "seat-ember",
        "tool" => "qua_gates_run",
        "outcome" => "ok"
      })
    )

    result =
      run_ok("qua_receipt_approve", %{"approved" => true, "receipt_path" => rel})

    assert result["ok"] == true
    assert result["approved_by"] == "omega-host"
    assert result["receipt_ref"] == "ledger://receipts/" <> receipt_id
    # the unit suite runs with the ledger disabled; the seed is
    # reported, never faked
    assert result["ledger"] == "ledger_disabled"
    assert result["pushed"] == false

    stamped = target |> File.read!() |> Jason.decode!()
    assert stamped["approved_by"] == "omega-host"
    assert is_binary(stamped["approved_at"])

    # The stamped receipt carries exactly the fields the kept
    # lead_receipt_check requires of a receipt (tool + outcome).
    assert stamped["tool"] == "qua_gates_run"
    assert stamped["outcome"] == "ok"

    # A receipt authored by the desk itself cannot be approved.
    File.write!(
      target,
      Jason.encode!(%{"bot" => "omega-host", "tool" => "x", "outcome" => "ok"})
    )

    assert run_error("qua_receipt_approve", %{"approved" => true, "receipt_path" => rel}) =~
             "self_approval"

    assert run_error("qua_receipt_approve", %{
             "approved" => true,
             "receipt_path" => "tmp-w1-receipts-#{uniq}/missing.json"
           }) =~ "not_found"
  end

  # ------------------------------------------------------------------
  # Events: emit lands in the store sys_events_query reads.

  test "lead_event_emit appends and sys_events_query filters the same store" do
    stored =
      run_ok("lead_event_emit", %{
        "approved" => true,
        "kind" => "w1.probe",
        "payload" => %{"surface" => "test", "session_id" => "s-1"}
      })

    assert stored["ok"] == true
    assert stored["stored"]["seq"] == 1
    assert stored["emitted"] == false

    all = run_ok("sys_events_query", %{})
    assert all["count"] == 1
    assert hd(all["rows"])["kind"] == "w1.probe"

    filtered = run_ok("sys_events_query", %{"kind" => "w1.probe", "session_id" => "s-1"})
    assert filtered["count"] == 1
    assert run_ok("sys_events_query", %{"kind" => "other"})["count"] == 0

    big = %{"blob" => String.duplicate("a", 5_000)}

    assert run_error("lead_event_emit", %{"approved" => true, "kind" => "x", "payload" => big}) =~
             "payload_too_large"
  end

  # ------------------------------------------------------------------
  # Bus: start registers a job; wait reports it; completion lands.

  test "lead_bus_start registers a job and lead_bus_wait reports its state" do
    started =
      run_ok("lead_bus_start", %{
        "approved" => true,
        "runtime" => "desk",
        "goal" => "probe the bus",
        "idempotency_key" => "w1-bus-1"
      })

    job = started["job"]
    assert job["status"] == "running"
    assert job["backend"] == "desk-registry"

    again =
      run_ok("lead_bus_start", %{
        "approved" => true,
        "runtime" => "desk",
        "goal" => "probe the bus",
        "idempotency_key" => "w1-bus-1"
      })

    assert again["job"]["job_id"] == job["job_id"]
    assert again["deduplicated"] == true

    waited = run_ok("lead_bus_wait", %{"job_id" => job["job_id"], "timeout_sec" => 1})
    assert waited["timed_out"] == true

    {:ok, _} = DeskCore.bus_complete(job["job_id"], %{"summary" => "done"})
    waited = run_ok("lead_bus_wait", %{"job_id" => job["job_id"], "timeout_sec" => 1})
    assert waited["timed_out"] == false
    assert waited["job"]["status"] == "completed"

    assert run_error("lead_bus_wait", %{"job_id" => "bus-nope"}) =~ "not_found"
  end

  # ------------------------------------------------------------------
  # Reads: docs search, ownership, render prompt

  test "lead_docs_search finds chunks in the docs root, bounded and noted" do
    result = run_ok("lead_docs_search", %{"query" => "desk core"})
    assert length(result["results"]) == 1
    hit = hd(result["results"])
    assert hit["document"] =~ "guide.md"
    assert hit["score"] >= 3
    assert result["note"] =~ "not a repository fact"
    assert run_error("lead_docs_search", %{"query" => ""}) =~ "query"
  end

  test "lead_ownership_resolve applies last-match-wins from ownership.yaml" do
    result =
      run_ok("lead_ownership_resolve", %{
        "paths" => ["lib/other.ex", "lib/cosmo_host/kept_tools.ex", "README.md"]
      })

    assert [
             %{"owner" => "omega-host", "mine" => true},
             %{"owner" => "desk-team", "mine" => false},
             %{"owner" => nil, "unowned" => true}
           ] = result["results"]
  end

  test "lead_render_prompt returns the assembled prompt and its sha256" do
    result = run_ok("lead_render_prompt", %{})
    assert result["prompt"] =~ "lead_docs_search"
    assert result["sha256"] == CosmoHost.Skills.sha256(result["prompt"])
  end

  # ------------------------------------------------------------------
  # sys_*: index SQL guard, cache, contract propose, artifact get

  test "sys_index_query refuses writes and reports the disabled ledger honestly" do
    assert run_error("sys_index_query", %{"sql" => "DELETE FROM continuum_receipts"}) =~
             "read-only"

    assert run_error("sys_index_query", %{"sql" => "SELECT 1; SELECT 2"}) =~ "single statement"

    result = run_ok("sys_index_query", %{"sql" => "SELECT 1"})
    assert result["rows"] == []
    assert result["error"] =~ "not_configured"
  end

  test "sys_cache set/get/delete round-trips and refuses credential shapes" do
    assert run_ok("sys_cache", %{
             "approved" => true,
             "action" => "set",
             "key" => "k1",
             "value" => "v1"
           })["ok"] ==
             true

    assert run_ok("sys_cache", %{"approved" => true, "action" => "get", "key" => "k1"})["value"] ==
             "v1"

    assert run_ok("sys_cache", %{"approved" => true, "action" => "delete", "key" => "k1"})[
             "deleted"
           ] ==
             true

    assert run_ok("sys_cache", %{"approved" => true, "action" => "get", "key" => "k1"})["value"] ==
             nil

    assert run_error("sys_cache", %{
             "approved" => true,
             "action" => "set",
             "key" => "k2",
             "value" => "AKIA" <> String.duplicate("A1", 8)
           }) =~ "secret_refused"
  end

  test "sys_contract_propose builds an unpushed bundle qua_contract_ack_status can read" do
    result =
      run_ok("sys_contract_propose", %{
        "approved" => true,
        "change_id" => "ct-w1",
        "surface" => "contracts/probe.ex",
        "body" => "defmodule Probe do\nend\n",
        "version" => "2",
        "summary" => "probe contract",
        "breaking" => false,
        "consumers_required" => ["omega-host"]
      })

    assert result["ok"] == true
    assert result["pushed"] == false
    assert result["bundle"]["files"]["contracts/changes/ct-w1.yaml"] =~ "change_id: ct-w1"

    status = run_ok("qua_contract_ack_status", %{"change_id" => "ct-w1"})
    assert status["consumers_required"] == ["omega-host"]
    assert status["missing"] == ["omega-host"]
    assert status["complete"] == false

    acked =
      run_ok("qua_contract_ack", %{
        "approved" => true,
        "change_id" => "ct-w1",
        "ack" => true,
        "note" => "consumed"
      })

    assert acked["ok"] == true

    status = run_ok("qua_contract_ack_status", %{"change_id" => "ct-w1"})
    assert status["acknowledged"] == ["omega-host"]
    assert status["complete"] == true

    assert run_error("qua_contract_ack", %{
             "approved" => true,
             "change_id" => "ct-w1",
             "ack" => false,
             "note" => "no"
           }) =~ "name the blocker"
  end

  test "sys_design_artifact_get reads a file at a ref and refuses escapes" do
    result = run_ok("sys_design_artifact_get", %{"path" => "cosmo_host/mix.exs", "ref" => "HEAD"})
    assert result["content"] =~ "defmodule"
    assert result["truncated"] == false

    assert run_error("sys_design_artifact_get", %{"path" => "../outside", "ref" => "HEAD"}) =~
             "repo-relative"

    assert run_error("sys_design_artifact_get", %{"path" => "no-such.md", "ref" => "HEAD"}) =~
             "not_found"
  end

  # ------------------------------------------------------------------
  # Review round 1 dispositions (PR #332): the fixes, proven.

  test "a corrupt desk store errors instead of silently resetting (F-25/F-41/F-53)", %{
    desk_root: desk_root
  } do
    File.write!(Path.join(desk_root, "intake.json"), "{not json")
    message = run_error("lead_intake_next", %{"approved" => true})
    assert message =~ "corrupt"
    # the corrupt file is untouched — never overwritten from a default
    assert File.read!(Path.join(desk_root, "intake.json")) == "{not json"
  end

  test "index query refuses a data-modifying CTE and write verbs (F-36/F-49)" do
    for sql <- [
          "WITH x AS (DELETE FROM t RETURNING *) SELECT * FROM x",
          "WITH x AS (SELECT 1) INSERT INTO t SELECT * FROM x",
          "SELECT * FROM t WHERE note = 'update'"
        ] do
      # the quoted-word case may pass the token guard; the CTE forms must not
      result = DeskCore.index_query(%{"sql" => sql})

      if String.contains?(sql, "DELETE") or String.contains?(sql, "INSERT") do
        assert {:error, _} = result
      end
    end
  end

  test "contract propose refuses a traversal change_id and non-string note (F-38/F-55/F-56)" do
    base = %{
      "surface" => "contracts/x.md",
      "body" => "b",
      "version" => "1",
      "summary" => "s",
      "breaking" => false,
      "consumers_required" => ["omega-host"]
    }

    assert {:error, _} = DeskCore.contract_propose(Map.put(base, "change_id", "../../evil"))
    assert {:error, _} = DeskCore.contract_propose(Map.put(base, "migration_note", %{"x" => 1}))
    assert {:ok, _} = DeskCore.contract_propose(Map.put(base, "change_id", "ct-fine-1"))
  end

  test "contract ack records a named consumer (F-54)" do
    {:ok, _} =
      DeskCore.contract_propose(%{
        "surface" => "contracts/y.md",
        "body" => "b",
        "version" => "1",
        "summary" => "s",
        "breaking" => false,
        "change_id" => "ct-consumer",
        "consumers_required" => ["other-bot"]
      })

    {:ok, acked} =
      DeskCore.contract_ack(%{
        "change_id" => "ct-consumer",
        "ack" => true,
        "consumer" => "other-bot"
      })

    assert [%{"bot" => "other-bot"}] = acked["acknowledgements"]

    {:ok, status} = DeskCore.contract_ack_status(%{"change_id" => "ct-consumer"})
    assert status["complete"] == true
  end

  test "F-1: concurrent intake submissions lose no orders (store transactions serialise)" do
    results =
      1..20
      |> Task.async_stream(fn i -> DeskCore.submit_intake("order #{i}", "local") end,
        max_concurrency: 20
      )
      |> Enum.map(fn {:ok, {:ok, record}} -> record end)

    assert length(Enum.uniq_by(results, & &1["intake_id"])) == 20
    assert DeskCore.intake_counts() == %{"open" => 20}
  end

  test "F-3/F-4: change_id traversal and git option injection are refused" do
    status = run_ok("qua_contract_ack_status", %{"change_id" => "../../etc/passwd"})
    assert status["consumers_required"] == []

    assert run_error("sys_design_artifact_get", %{
             "path" => "cosmo_host/mix.exs",
             "ref" => "--output=/tmp/w1-pwn"
           }) =~ "plain VCS ref"
  end

  test "F-6/F-15: a credential shape nested in a structured cache value is refused" do
    assert run_error("sys_cache", %{
             "approved" => true,
             "action" => "set",
             "key" => "nested",
             "value" => %{"token" => "AKIA" <> String.duplicate("B2", 8)}
           }) =~ "secret_refused"
  end

  test "F-8: ack status follows each consumer's latest record" do
    run_ok("sys_contract_propose", %{
      "approved" => true,
      "change_id" => "ct-w2",
      "surface" => "contracts/probe2.ex",
      "body" => "defmodule Probe2 do\nend\n",
      "version" => "1",
      "summary" => "probe 2",
      "breaking" => false,
      "consumers_required" => ["omega-host"]
    })

    run_ok("qua_contract_ack", %{
      "approved" => true,
      "change_id" => "ct-w2",
      "ack" => false,
      "note" => "blocked on the missing migration plan"
    })

    status = run_ok("qua_contract_ack_status", %{"change_id" => "ct-w2"})
    assert status["complete"] == false
    assert length(status["rejected"]) == 1

    run_ok("qua_contract_ack", %{
      "approved" => true,
      "change_id" => "ct-w2",
      "ack" => true,
      "note" => "consumed after fix"
    })

    status = run_ok("qua_contract_ack_status", %{"change_id" => "ct-w2"})
    assert status["rejected"] == []
    assert status["complete"] == true
  end

  test "F-9: a corrupt non-final event line is an error, not a silent drop" do
    run_ok("lead_event_emit", %{"approved" => true, "kind" => "w1.one"})
    run_ok("lead_event_emit", %{"approved" => true, "kind" => "w1.two"})
    path = Path.join(DeskCore.root(), "events.ndjson")
    lines = path |> File.read!() |> String.split("\n", trim: true)
    File.write!(path, Enum.join([hd(lines), "{corrupt", List.last(lines)], "\n") <> "\n")
    assert run_error("sys_events_query", %{}) =~ "corrupt"
  end

  defmodule IssueThread do
    @moduledoc false
    @behaviour Plug

    @impl true
    def init(test), do: test

    @impl true
    def call(conn, test) do
      {:ok, raw, conn} = Plug.Conn.read_body(conn)
      send(test, {:comment, conn.request_path, Jason.decode!(raw)["body"]})
      Plug.Conn.send_resp(conn, 201, ~s({"id":1}))
    end
  end

  test "intake is deduped by link and its ack comments on the GitHub issue" do
    server =
      start_supervised!(
        {Bandit, plug: {IssueThread, self()}, port: 0, ip: {127, 0, 0, 1}, startup_log: false}
      )

    {:ok, {_address, port}} = ThousandIsland.listener_info(server)
    previous = Application.fetch_env(:cosmo_host, :tracker)

    Application.put_env(:cosmo_host, :tracker,
      github: [token: "g-token", api_url: "http://127.0.0.1:#{port}"]
    )

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:cosmo_host, :tracker, value)
        :error -> Application.delete_env(:cosmo_host, :tracker)
      end
    end)

    url = "https://github.com/acme/app/issues/5"
    {:ok, order} = DeskCore.submit_intake("fix it", "github", [url])
    assert {:ok, ^order} = DeskCore.submit_intake("fix it again", "github", [url])
    assert DeskCore.intake_counts() == %{"open" => 1}

    acked =
      run_ok("lead_intake_ack", %{
        "intake_id" => order["intake_id"],
        "status" => "done",
        "approved" => true
      })

    assert acked["notify"] == %{"delivered" => true, "target" => url}
    assert_receive {:comment, "/repos/acme/app/issues/5/comments", body}, 5_000
    assert body =~ "<!-- cosmo:intake:#{order["intake_id"]} -->"
    assert body =~ ": done"
  end
end
