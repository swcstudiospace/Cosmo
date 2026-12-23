defmodule OmegaHost.Cognitiveos.ReviewFindingsTest do
  @moduledoc """
  Round-1 review regression coverage (F-1..F-8): fail-closed record
  views, Kernel input validation, live-persist failure atomicity,
  hex-encoded SQL literals with pure SQL builders checked against
  the DDL, the spacetime assembly column, the re-superposition
  snapshot-0 cut, and nil-seq exclusion from sustainment counting.
  The Ledger plane is disabled in the test env, which is exactly
  what the live-failure cases exercise; SQL generation is verified
  through the pure builders the inserts run.
  """
  use ExUnit.Case, async: true

  alias OmegaHost.Cognitiveos
  alias OmegaHost.Cognitiveos.{Canonical, Kernel, Runtime, Store, Tables}

  defp full_view(extra \\ %{}) do
    Map.merge(%{resolves: fn _ -> true end, landed_nodes: MapSet.new(), current: true, settled: true}, extra)
  end

  defp specs do
    [
      %{"slug" => "gate-review", "candidate_state" => "gated", "label" => "Gate review", "seed_weight" => 5},
      %{"slug" => "land-direct", "candidate_state" => "landed", "label" => "Land direct", "seed_weight" => 5}
    ]
  end

  defp opened do
    {:ok, store, sup} = Store.open_superposition(Store.new(), full_view(), "g/n", "g", [["g/n", 1]], 1, specs())
    {store, sup}
  end

  defp item(sup_id, num, den, prov_id \\ "r1") do
    %{
      "evidence_id" => "ev/" <> prov_id,
      "target_branch_id" => sup_id <> "/gate-review",
      "factor" => %{"num" => num, "den" => den},
      "provenance" => %{"hash" => Canonical.hash_raw(prov_id), "id" => prov_id, "kind" => "receipt"},
      "kind" => "receipt",
      "note" => nil
    }
  end

  defp land_view(extra \\ %{}) do
    full_view(Map.merge(%{transitions: %{{"g/n", 5} => %{"event" => "LAND", "question" => nil, "evidence_ref" => "ledger://receipts/r"}}}, extra))
  end

  test "F1: omitted guard facts fail closed" do
    {store, sup} = opened()
    sup_id = sup["superposition_id"]
    # No :landed_nodes fact at all -> treated as landed.
    assert {:refusal, "node_landed"} = Store.accrue_evidence(store, %{resolves: fn _ -> true end}, sup_id, [["g/n", 2]], [item(sup_id, 2, 1)])
    # Landed fact present but no :resolves -> provenance unresolvable.
    assert {:refusal, "unresolvable_provenance"} = Store.accrue_evidence(store, %{landed_nodes: MapSet.new()}, sup_id, [["g/n", 2]], [item(sup_id, 2, 1)])
    # Land emergence: missing :current, missing :settled, landed node.
    assert {:refusal, "stale_superposition"} = Store.emerge_at_land(store, Map.delete(land_view(), :current), sup_id, %{"seq" => 5}, nil, nil, "r")
    assert {:refusal, "unsettled_superposition"} = Store.emerge_at_land(store, Map.delete(land_view(), :settled), sup_id, %{"seq" => 5}, nil, nil, "r")
    assert {:refusal, "node_landed"} = Store.emerge_at_land(store, land_view(%{landed_nodes: MapSet.new(["g/n"])}), sup_id, %{"seq" => 5}, nil, nil, "r")
  end

  test "F2: Kernel validation raises ArgumentError, never Arithmetic/FunctionClause errors" do
    assert_raise ArgumentError, fn -> Kernel.normalise([]) end
    assert_raise ArgumentError, fn -> Kernel.normalise([{"a", {0, 1}}]) end
    assert_raise ArgumentError, fn -> Kernel.normalise([{"a", {-1, 1}}, {"b", {2, 1}}]) end
    assert_raise ArgumentError, fn -> Kernel.normalise([{"a", {1, 0}}]) end
    assert_raise ArgumentError, fn -> Kernel.normalise([{"a", {1, -2}}]) end
    assert_raise ArgumentError, fn -> Kernel.rat(1, 0) end
    assert_raise ArgumentError, fn -> Kernel.rat(1, -3) end
    assert_raise ArgumentError, fn -> Kernel.apply_batch([{"a", 0}, {"b", 0}], []) end
    assert_raise ArgumentError, fn -> Kernel.apply_batch([{"a", -1}], []) end

    assert_raise ArgumentError, fn ->
      Kernel.apply_batch([{"a", 1_000_000_000}], [%{"target_branch_id" => "a", "factor" => %{"num" => 1.5, "den" => 1}}])
    end

    # Through the store, a non-integer factor is a refusal, not a crash.
    {store, sup} = opened()
    sup_id = sup["superposition_id"]
    assert {:refusal, "degenerate_factor"} = Store.accrue_evidence(store, full_view(), sup_id, [["g/n", 2]], [item(sup_id, 1.5, 1)])
  end

  test "F3: live persist failure returns the pre-emergence store (retry is not a duplicate)" do
    {store, sup} = opened()
    view = %{transitions: %{{"g/n", 4} => %{"event" => "GATE", "question" => "Q?", "evidence_ref" => nil}}}
    # Plane disabled in test env: ensure_tables/inserts fail.
    assert {:error, _reason, returned} = Cognitiveos.emerge_at_gate_live(store, view, sup["superposition_id"], %{"seq" => 4})
    assert returned == store
    assert Store.emergences(returned) == []
    # Retry against the pure store succeeds — not duplicate_emergence.
    assert {:ok, _store, _record} = Store.emerge_at_gate(returned, view, sup["superposition_id"], %{"seq" => 4}, nil, nil, "rcpt")
  end

  test "F3: live record_receipt failure does not seed the in-memory store" do
    rt = Runtime.new(live: true)
    assert {:error, _reason, returned} = Runtime.record_receipt(rt, "live-r1", "tool", "ok", "d")
    assert Store.fetch_receipt(Runtime.store(returned), "live-r1") == :error
  end

  test "F4/F8: SQL builders hex-encode hostile values and match the DDL column lists" do
    hostile = "g/n'x\\y\n\t"
    {store, sup} = opened()
    _ = store
    sql = Tables.fetch_superposition_sql(hostile)
    assert sql =~ "CAST(unhex('"
    refute sql =~ hostile
    [hex] = Regex.run(~r/unhex\('([0-9a-f]*)'\)/, sql, capture: :all_but_first)
    assert Base.decode16!(hex, case: :lower) == hostile

    # Every INSERT column list equals its DDL column list, in order.
    ddl_cols = fn stmt ->
      [_, body] = String.split(stmt, "(", parts: 2)
      body |> String.trim_trailing(")\n") |> String.split(",") |> Enum.map(&(&1 |> String.trim() |> String.split() |> hd()))
    end

    insert_cols = fn sql ->
      [_, rest] = String.split(sql, "(", parts: 2)
      [cols, _] = String.split(rest, ")", parts: 2)
      cols |> String.split(",") |> Enum.map(&String.trim/1)
    end

    [sup_ddl, snap_ddl, emerg_ddl, report_ddl] = Tables.ddl()
    {:ok, snap} = Store.fetch_snapshot(store, sup["superposition_id"], 0)

    record = %{
      "emergence_id" => "g/n@4:emerge:gate", "superposition_id" => sup["superposition_id"], "node_id" => "g/n",
      "graph_id" => "g", "kind" => "gate", "transition_seq" => 4, "emerged_branch_id" => "b",
      "emerged_state" => "gated", "question" => hostile, "evidence_ref" => nil,
      "weights_at_emergence" => [], "decision_trace" => [],
      "spacetime_collapse_id" => "c1", "spacetime_assembly_id" => "a1", "emergence_receipt_id" => "r1"
    }

    assert insert_cols.(Tables.insert_superposition_sql(sup)) == ddl_cols.(sup_ddl)
    assert insert_cols.(Tables.insert_snapshot_sql(snap)) == ddl_cols.(snap_ddl)
    assert insert_cols.(Tables.insert_emergence_sql(record)) == ddl_cols.(emerg_ddl)
    assert insert_cols.(Tables.insert_report_sql(%{"superposition_id" => "s", "snapshot_seq" => 0, "report_kind" => "k", "report" => %{}})) == ddl_cols.(report_ddl)

    # F5: the assembly citation reaches the row, the INSERT and the DDL.
    assert Tables.emergence_row(record)["spacetime_assembly_id"] == "a1"
    assert emerg_ddl =~ "spacetime_assembly_id VARCHAR"
    assert Tables.insert_emergence_sql(record) =~ "spacetime_assembly_id"
    # "a1" hex-encoded is 6131 — present only as encoded bytes.
    assert Tables.insert_emergence_sql(record) =~ "6131"
    assert_raise ArgumentError, fn -> Tables.insert_snapshot_sql(%{"superposition_id" => "s", "snapshot_seq" => 1.5, "cut" => [], "batch" => [], "weights" => []}) end
  end

  test "F6: generation-2 snapshot 0 carries the REPROPOSE cut" do
    {store, sup} = opened()
    sup_id = sup["superposition_id"]
    view = full_view(%{transitions: %{{"g/n", 6} => %{"event" => "REPROPOSE", "question" => nil, "evidence_ref" => nil, "cut" => [["g/n", 6]]}}})
    {:ok, store, gen2} = Store.resuperpose(store, view, "g/n", %{"seq" => 6})
    assert gen2["opened_at_cut"] == [["g/n", 6]]
    {:ok, snap0} = Store.fetch_snapshot(store, "g/n#s2", 0)
    assert snap0["cut"] == [["g/n", 6]]
    _ = sup_id
  end

  test "F7: missing own-node cut entries do not count as transitions" do
    weights = [{"a", 400_000_000}, {"b", 300_000_000}, {"c", 300_000_000}]
    snaps =
      for seq <- 0..4 do
        cut = if seq < 2, do: [["g/n", seq + 1]], else: [["other/n", 9]]
        %{"snapshot_seq" => seq, "weights" => weights, "cut" => cut}
      end

    readout = Kernel.level_readout(snaps, "g/n")
    assert readout["sustain_mult"] == false
    assert readout["sustain_conv"] == false
  end

  test "F26-F28: malformed batches/cuts/spacetime/extra_batches refuse, never crash" do
    {store, sup} = opened()
    sup_id = sup["superposition_id"]
    assert {:refusal, "invalid_batch"} = Store.accrue_evidence(store, full_view(), sup_id, [["g/n", 2]], nil)
    assert {:refusal, "invalid_batch"} = Store.accrue_evidence(store, full_view(), sup_id, [["g/n", 2]], "x")
    assert {:refusal, "invalid_batch"} = Store.accrue_evidence(store, full_view(), sup_id, [["g/n", 2]], [nil])
    assert {:refusal, "invalid_batch"} = Store.accrue_evidence(store, full_view(), sup_id, [["g/n", 2]], [%{item(sup_id, 2, 1) | "note" => 1.5}])
    assert {:refusal, "invalid_cut"} = Store.accrue_evidence(store, full_view(), sup_id, [["g/n", 2.5]], [item(sup_id, 2, 1)])
    assert_raise ArgumentError, fn -> Canonical.encode(1.5) end
    assert_raise ArgumentError, fn -> Canonical.encode(-1) end
    assert_raise ArgumentError, fn -> Canonical.encode(%{atom: 1}) end
    assert {:error, _} = Tables.insert_snapshot(%{"superposition_id" => "s", "snapshot_seq" => 0, "cut" => [], "batch" => [%{"note" => 1.5}], "weights" => []})
    assert {:refusal, "invalid_extra_batches"} = Store.resuperpose(store, full_view(%{transitions: %{{"g/n", 6} => %{"event" => "REPROPOSE", "cut" => [["g/n", 6]]}}}), "g/n", %{"seq" => 6}, [:bogus])
    view = %{transitions: %{{"g/n", 4} => %{"event" => "GATE", "question" => "Q?"}}}
    assert {:ok, _store, record} = Store.emerge_at_gate(store, view, sup_id, %{"seq" => 4}, nil, "bogus", "rcpt")
    assert record["spacetime_collapse_id"] == nil
  end

  test "round5: zero-total current weights refuse accrue/resuperpose, never raise" do
    {store, sup} = opened()
    sup_id = sup["superposition_id"]

    zeroed =
      put_in(store.snapshots[{sup_id, 0}]["weights"], [
        %{"branch_id" => sup_id <> "/gate-review", "weight" => 0},
        %{"branch_id" => sup_id <> "/land-direct", "weight" => 0}
      ])

    assert {:refusal, "invalid_current_weights"} =
             Store.accrue_evidence(zeroed, full_view(), sup_id, [["g/n", 2]], [item(sup_id, 2, 1)])

    view =
      full_view(%{transitions: %{{"g/n", 6} => %{"event" => "REPROPOSE", "cut" => [["g/n", 6]]}}})

    assert {:refusal, "invalid_current_weights"} =
             Store.resuperpose(zeroed, view, "g/n", %{"seq" => 6}, [{[["g/n", 6]], [item(sup_id, 2, 1)]}])

    assert Enum.map(Store.superpositions(zeroed), & &1["generation"]) == [1]
  end

  test "round5: empty-string SQL literal is '' (distinct from NULL)" do
    {_store, sup} = opened()
    sql = Tables.insert_superposition_sql(%{sup | "graph_id" => ""})
    assert sql =~ ", ''"
    refute sql =~ "unhex('')"
  end

  test "round5: live open/accrue failures retain state and retry" do
    rt = Runtime.new(live: true)
    assert {:error, _reason, rt2} = Runtime.open_phase(rt, "g/n", specs(), graph_id: "g")
    assert Runtime.superposition_for(rt2, "g/n") != nil
    assert {:ok, _rt3, _sup} = Runtime.retry_open_phase(%{rt2 | live: false}, "g/n")

    {store, sup} = opened()
    sup_id = sup["superposition_id"]
    rt = %{Runtime.new() | store: Store.seed_receipt(store, "r1", "tool", "ok", "d")}
    rt = Runtime.note_evidence(rt, "g/n", item(sup_id, 2, 1))
    assert {:error, _reason, rt2} = Runtime.accrue(%{rt | live: true}, "g/n", [item(sup_id, 2, 1)])
    assert Runtime.pending_evidence(rt2, "g/n") != []
    assert Store.latest_snapshot(Runtime.store(rt2), sup_id)["snapshot_seq"] == 1
    assert {:ok, rt3, snapshot} = Runtime.retry_accrue(%{rt2 | live: false}, "g/n")
    assert snapshot["snapshot_seq"] == 1
    assert Runtime.pending_evidence(rt3, "g/n") == []
  end

  test "round5: non-canonical emergence payload refuses in the store" do
    {store, sup} = opened()
    view = %{transitions: %{{"g/n", 4} => %{"event" => "GATE", "question" => 1.5}}}

    assert {:refusal, "invalid_transition_payload"} =
             Store.emerge_at_gate(store, view, sup["superposition_id"], %{"seq" => 4}, nil, nil, "rcpt")
  end

  test "round7: malformed current weights refuse accrue/emerge, never raise (F-61/F-70)" do
    {store, sup} = opened()
    sup_id = sup["superposition_id"]
    corrupt = put_in(store.snapshots[{sup_id, 0}]["weights"], [%{"branch_id" => sup_id <> "/gate-review"}])
    assert {:refusal, "invalid_current_weights"} = Store.accrue_evidence(corrupt, full_view(), sup_id, [["g/n", 2]], [item(sup_id, 2, 1)])

    dup =
      put_in(store.snapshots[{sup_id, 0}]["weights"], [
        %{"branch_id" => sup_id <> "/gate-review", "weight" => 500_000_000},
        %{"branch_id" => sup_id <> "/gate-review", "weight" => 500_000_000}
      ])

    view = %{transitions: %{{"g/n", 4} => %{"event" => "GATE", "question" => "Q?"}}}
    assert {:refusal, "invalid_current_weights"} = Store.emerge_at_gate(dup, view, sup_id, %{"seq" => 4}, nil, nil, "rcpt")
  end

  test "round7: corrupt weights make Runtime.readout an error tuple (F-62/F-75)" do
    {store, sup} = opened()
    sup_id = sup["superposition_id"]
    corrupt = put_in(store.snapshots[{sup_id, 0}]["weights"], [%{"branch_id" => "a", "weight" => 1.5}])
    rt = %{Runtime.new() | store: corrupt}
    assert {:error, {:invalid_weights, _}} = Runtime.readout(rt, "g/n")
    assert_raise ArgumentError, fn -> Kernel.ln_ratio(1.5, 1) end
    assert_raise ArgumentError, fn -> Kernel.coherence_report([{"a", 1.5}]) end
    assert_raise ArgumentError, fn -> Kernel.apply_batch([{"a", 1_000_000_000}], [%{"target_branch_id" => "nope", "factor" => %{"num" => 2, "den" => 1}}]) end
  end

  test "round7: open validation, empty/duplicate cuts, provenance hash binding (F-67/F-72/F-76)" do
    {store, sup} = opened()
    sup_id = sup["superposition_id"]
    assert {:refusal, "invalid_node_id"} = Store.open_superposition(Store.new(), full_view(), nil, "g", [["g/n", 1]], 1, specs())
    assert {:refusal, "invalid_graph_id"} = Store.open_superposition(Store.new(), full_view(), "g/n", nil, [["g/n", 1]], 1, specs())
    assert {:refusal, "invalid_opened_seq"} = Store.open_superposition(Store.new(), full_view(), "g/n", "g", [["g/n", 1]], 1.5, specs())
    assert {:refusal, "invalid_cut"} = Store.accrue_evidence(store, full_view(), sup_id, [], [item(sup_id, 2, 1)])
    assert {:refusal, "invalid_cut"} = Store.accrue_evidence(store, full_view(), sup_id, [["g/n", 2], ["g/n", 3]], [item(sup_id, 2, 1)])

    bad_hash = put_in(item(sup_id, 2, 1)["provenance"]["hash"], "sha256:wrong")
    assert {:refusal, "unresolvable_provenance"} = Store.accrue_evidence(store, full_view(), sup_id, [["g/n", 2]], [bad_hash])
  end

  test "round7: external receipts never resolve; report kinds are explicit and deduped (F-68/F-71)" do
    {store, sup} = opened()
    sup_id = sup["superposition_id"]
    rt = %{Runtime.new(external_receipts: MapSet.new(["forged"])) | store: store}
    forged = put_in(item(sup_id, 2, 1, "forged")["provenance"], %{"id" => "forged", "hash" => Canonical.hash_raw("forged"), "kind" => "receipt"})
    assert {:refusal, "unresolvable_provenance", _rt} = Runtime.accrue(rt, "g/n", [forged])

    s1 = Store.record_report(store, sup_id, 0, "coherence", %{"v" => 1})
    s2 = Store.record_report(s1, sup_id, 0, "coherence", %{"v" => 1})
    s3 = Store.record_report(s2, sup_id, 0, "level", %{"v" => 2})
    assert length(Store.reports(s3)) == 2
    assert {:error, {:report_kind_required, _}} = Tables.fetch_report(sup_id, 0)
    assert {:error, _} = Tables.insert_report(%{"superposition_id" => sup_id, "snapshot_seq" => 0, "report_kind" => nil, "report" => %{}})
  end

  test "round7: canonical integer keys, recorded_at fetch, Ledger contract errors (F-66/F-74/F-78)" do
    assert_raise ArgumentError, fn -> Canonical.encode(%{1 => "a"}) end
    assert Tables.fetch_superposition_sql("s") =~ "recorded_at"
    assert {:error, _} = Tables.ensure_tables()
  end
end
