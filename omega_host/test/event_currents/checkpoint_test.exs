defmodule OmegaHost.EventCurrents.CheckpointTest do
  @moduledoc """
  The checkpoint verifier's pure core and the three-layer LAND guard
  it feeds (design §4): the verifier — not the consumer — writes the
  evidence; a claimed position the independent read does not confirm
  fails; a non-zero gap fails; a self-scored pass never satisfies the
  outcome-typed guard; the [PROPOSED] checkpoint monotonicity domain
  check refuses regressions and silent gaps.

  The plane lookups are injected (the K11 test's shape), so every
  layer is proven in the plane-disabled suite.
  """
  use ExUnit.Case, async: true

  alias OmegaHost.Continuum.Machine
  alias OmegaHost.EventCurrents.Checkpoint
  alias OmegaHost.Learning.LandGuard

  @node "event-currents/orders/epoch-billing-1"
  @at "2026-12-24T00:00:00.000Z"

  defp input(overrides \\ %{}) do
    Map.merge(
      %{
        "stream_subject" => "orders.events",
        "epoch_node_id" => @node,
        "subscription" => "sub-billing",
        "window_start" => 0,
        "window_end" => 100,
        "claimed" => %{"stream_seq" => 500, "consumer_seq" => 100},
        "observed" => %{"stream_seq" => 500, "consumer_seq" => 100},
        "previous" => nil,
        "at" => @at
      },
      overrides
    )
  end

  defp active_machine do
    m = Machine.new(@node, "epoch: epoch-billing-1", "currents-tests")
    {:ok, m, _} = Machine.send(m, %{"type" => "ACTIVATE", "at" => @at})
    m
  end

  # An in-memory evidence store behind the verifier's seams: seeded
  # receipts resolve, seeded outcomes are fetchable, everything else
  # is unresolvable / absent — the ledger's behaviour, in miniature.
  defp memory_seams do
    {:ok, agent} = Agent.start_link(fn -> %{"receipts" => %{}, "outcomes" => %{}, "checkpoint" => nil} end)

    seed = fn receipt_id, verification ->
      outcome = Checkpoint.outcome_attrs(verification, receipt_id, @node)

      Agent.update(agent, fn s ->
        %{
          s
          | "receipts" => Map.put(s["receipts"], receipt_id, verification),
            "outcomes" => Map.put(s["outcomes"], receipt_id, outcome),
            "checkpoint" => verification["checkpoint"] || s["checkpoint"]
        }
      end)

      :ok
    end

    resolve = fn ref ->
      case LandGuard.outcome_id_from_ref(ref) do
        id when is_binary(id) ->
          if Agent.get(agent, &Map.has_key?(&1["receipts"], id)), do: {:ok, id}, else: :unresolvable

        _ ->
          :unresolvable
      end
    end

    outcome_fun = fn id ->
      case Agent.get(agent, &Map.fetch(&1["outcomes"], id)) do
        {:ok, outcome} -> {:ok, outcome}
        :error -> :none
      end
    end

    checkpoint_fun = fn _node ->
      case Agent.get(agent, & &1["checkpoint"]) do
        nil -> :none
        row -> {:ok, row}
      end
    end

    receipt_fun = fn id ->
      case Agent.get(agent, &Map.fetch(&1["receipts"], id)) do
        {:ok, v} ->
          {:ok,
           %{
             "tool" => v["tool"],
             "outcome" => v["outcome"],
             "correlation_id" => @node,
             "detail" => v["detail"]
           }}

        :error ->
          :none
      end
    end

    [
      seed_fun: seed,
      resolve_fun: resolve,
      outcome_fun: outcome_fun,
      policy_fun: fn _graph -> "outcome-typed" end,
      checkpoint_fun: checkpoint_fun,
      receipt_fun: receipt_fun
    ]
  end

  # ----------------------------------------------------------------
  # Pure core

  test "verify passes when the independent read confirms the claim at the window end, gap zero" do
    v = Checkpoint.verify(input(%{"receipt_id" => "currents-ckpt-1"}))
    assert v["verdict"] == "pass"
    assert v["outcome"] == "pass"
    assert v["failing"] == []
    assert v["gap"] == 0
    assert v["tool"] == "event-currents.checkpoint"

    detail = v["detail"]
    assert detail["stream_subject"] == "orders.events"
    assert detail["claimed_consumer_seq"] == 100
    assert detail["observed_consumer_seq"] == 100
    assert detail["window_start"] == 0
    assert detail["window_end"] == 100

    # The proven checkpoint is a registry-shaped row: progress in
    # receipts/registry rows, not in any machine field.
    row = v["checkpoint"]
    assert row["epoch_node_id"] == @node
    assert row["subscription"] == "event-currents/orders/sub-billing"
    assert row["stream_seq"] == 500
    assert row["consumer_seq"] == 100
    assert row["receipt_id"] == "currents-ckpt-1"
    assert row["checkpoint_at"] == @at
  end

  test "verify fails when the consumer's claim does not match the independent read" do
    v = Checkpoint.verify(input(%{"claimed" => %{"stream_seq" => 500, "consumer_seq" => 100},
                                  "observed" => %{"stream_seq" => 498, "consumer_seq" => 98}}))
    assert v["verdict"] == "fail"
    assert "claimed-matches-observed" in v["failing"]
    assert v["checkpoint"] == nil
  end

  test "verify fails when claimed and observed sequences are strings, even when equal" do
    evil = "500), ('x', 'y"
    v =
      Checkpoint.verify(
        input(%{"claimed" => %{"stream_seq" => evil, "consumer_seq" => 100},
                "observed" => %{"stream_seq" => evil, "consumer_seq" => 100}})
      )

    assert v["verdict"] == "fail"
    assert "integer-sequences" in v["failing"]
    assert v["checkpoint"] == nil
  end

  test "verify fails on a non-zero delivery gap — delivery has not reached the window end" do
    v = Checkpoint.verify(input(%{"claimed" => %{"stream_seq" => 490, "consumer_seq" => 90},
                                  "observed" => %{"stream_seq" => 490, "consumer_seq" => 90}}))
    assert v["verdict"] == "fail"
    assert v["gap"] == 10
    assert "window-complete" in v["failing"]
    assert Checkpoint.block_reason(v) =~ "window-complete"
  end

  test "outcome_attrs: the verifier scores as verifier, the outcome id is the receipt id" do
    v = Checkpoint.verify(input())
    attrs = Checkpoint.outcome_attrs(v, "currents-ckpt-1", @node)
    assert attrs["outcome_id"] == "currents-ckpt-1"
    assert attrs["scorer_kind"] == "verifier"
    assert attrs["scorer_id"] == "event-currents.checkpoint-verifier"
    assert attrs["verdict"] == "pass"
    assert {:ok, validated} = OmegaHost.Learning.Outcome.validate(attrs)
    assert validated["score"] == 1.0
  end

  test "F-2: reverify_evidence reproduces a genuine pass and refuses forged/regressed ones" do
    v = Checkpoint.verify(input(%{"receipt_id" => "currents-ckpt-r1"}))
    assert :ok = Checkpoint.reverify_evidence(v, "currents-ckpt-r1", nil)

    forged_detail = put_in(v["detail"]["observed_consumer_seq"], 999)
    forged = %{v | "detail" => forged_detail, "checkpoint" => put_in(v["checkpoint"]["consumer_seq"], 999)}
    assert {:error, :evidence_not_reverified} = Checkpoint.reverify_evidence(forged, "currents-ckpt-r1", nil)

    flipped = %{v | "verdict" => "pass", "outcome" => "pass"}
    # The regression: consumer_seq fell to 50 against the same
    # window [0, 100] the genuine pass proved — a 50-message gap.
    regressed = Checkpoint.verify(input(%{"claimed" => %{"stream_seq" => 500, "consumer_seq" => 50},
                                          "observed" => %{"stream_seq" => 500, "consumer_seq" => 50},
                                          "receipt_id" => "currents-ckpt-r2"}))
    assert regressed["verdict"] == "fail"
    assert {:error, :evidence_not_reverified} =
             Checkpoint.reverify_evidence(%{regressed | "verdict" => "pass", "outcome" => "pass"}, "currents-ckpt-r2", nil)
    _ = flipped

    later =
      Checkpoint.verify(
        input(%{
          "previous" => %{"consumer_seq" => 100, "stream_seq" => 500},
          "window_start" => 100,
          "window_end" => 140,
          "claimed" => %{"stream_seq" => 640, "consumer_seq" => 140},
          "observed" => %{"stream_seq" => 640, "consumer_seq" => 140},
          "receipt_id" => "currents-ckpt-r3"
        })
      )

    assert :ok = Checkpoint.reverify_evidence(later, "currents-ckpt-r3", %{"consumer_seq" => 100, "stream_seq" => 500})
    assert {:error, :evidence_not_reverified} = Checkpoint.reverify_evidence(later, "currents-ckpt-r3", nil)
  end

  # ----------------------------------------------------------------
  # [PROPOSED] checkpoint monotonicity — domain check, not kernel law

  test "[PROPOSED] monotonicity: a regression in proven consumer_seq is refused" do
    previous = %{"consumer_seq" => 100, "stream_seq" => 500}
    assert {:refused, why} = Checkpoint.monotonicity_check(previous, 100, 100)
    assert why =~ "PROPOSED checkpoint monotonicity"
    assert {:refused, _} = Checkpoint.monotonicity_check(previous, 100, 90)
    assert :ok = Checkpoint.monotonicity_check(previous, 100, 140)
    # F-98: zero-progress genesis is refused, progress passes.
    assert {:refused, _} = Checkpoint.monotonicity_check(nil, 0, 0)
    assert :ok = Checkpoint.monotonicity_check(nil, 0, 1)
  end

  test "[PROPOSED] monotonicity: a window that does not start at the predecessor's proven end is a silent gap, refused" do
    previous = %{"consumer_seq" => 100, "stream_seq" => 500}
    assert {:refused, why} = Checkpoint.monotonicity_check(previous, 105, 140)
    assert why =~ "silent gap"
  end

  test "[PROPOSED] monotonicity: verify itself fails a regressing epoch, and monotone_sequence? reads rows" do
    v =
      Checkpoint.verify(
        input(%{
          "previous" => %{"consumer_seq" => 100, "stream_seq" => 500},
          "window_start" => 100,
          "window_end" => 100,
          "claimed" => %{"stream_seq" => 500, "consumer_seq" => 100},
          "observed" => %{"stream_seq" => 500, "consumer_seq" => 100}
        })
      )

    assert v["verdict"] == "fail"
    assert "checkpoint-monotonicity" in v["failing"]

    assert Checkpoint.monotone_sequence?([%{"consumer_seq" => 100}, %{"consumer_seq" => 140}])
    refute Checkpoint.monotone_sequence?([%{"consumer_seq" => 100}, %{"consumer_seq" => 100}])
    refute Checkpoint.monotone_sequence?([%{"consumer_seq" => 140}, %{"consumer_seq" => 100}])
  end

  # ----------------------------------------------------------------
  # The three-layer LAND guard over a pure machine

  defp fixed_guard(outcome_result, policy \\ "outcome-typed") do
    row = %{
      "epoch_node_id" => @node,
      "subscription" => "event-currents/orders/sub-billing",
      "stream_seq" => 500,
      "consumer_seq" => 100,
      "receipt_id" => "currents-ckpt-x"
    }

    detail = %{
      "epoch_node_id" => @node,
      "observed_stream_seq" => 500,
      "observed_consumer_seq" => 100,
      "window_start" => 0,
      "window_end" => 100,
      "checks" => [%{"name" => "window-complete", "result" => "pass"}]
    }

    receipt_row = %{
      "tool" => "event-currents.checkpoint",
      "outcome" => "pass",
      "correlation_id" => @node,
      "detail" => detail
    }

    [
      resolve_fun: fn _ref -> {:ok, "currents-ckpt-x"} end,
      policy_fun: fn _graph -> policy end,
      outcome_fun: fn _id -> outcome_result end,
      checkpoint_fun: fn _node -> {:ok, row} end,
      receipt_fun: fn _id -> {:ok, receipt_row} end
    ]
  end

  defp outcome(overrides) do
    {:ok,
     Map.merge(
       %{
         "verdict" => "pass",
         "scorer_kind" => "verifier",
         "node_id" => @node,
         "episode_id" => @node,
         "artefact_ref" => @node,
         "evidence_refs" => ["checkpoint:#{@node}@consumer_seq=100"]
       },
       overrides
     )}
  end

  test "land: an empty ref is refused at the machine layer, machine unchanged" do
    m = active_machine()
    assert {:refused, "empty evidence ref", ^m} = Checkpoint.land(m, "")
    assert {:refused, "empty evidence ref", ^m} = Checkpoint.land(m, nil)
  end

  test "land: a fabricated ref is refused at the driver layer, machine unchanged" do
    m = active_machine()
    opts = [resolve_fun: fn _ref -> :unresolvable end]
    assert {:refused, "evidence ref does not resolve", ^m} = Checkpoint.land(m, "ledger://receipts/nope", opts)
  end

  test "land: a real ref with verifier-pass outcome-typed evidence lands" do
    m = active_machine()

    assert {:ok, landed, record} =
             Checkpoint.land(m, "ledger://receipts/currents-ckpt-x", fixed_guard(outcome(%{})))

    assert Machine.state(landed) == "landed"
    assert record["event"] == "LAND"
  end

  test "checkpoint verifier independence: a self-reported checkpoint without a verifier receipt cannot land" do
    m = active_machine()
    ref = "ledger://receipts/consumer-self-report-1"

    # The consumer's own pass, scored by itself: stored, never sufficient.
    assert {:refused, why, ^m} =
             Checkpoint.land(m, ref, fixed_guard(outcome(%{"scorer_kind" => "self", "scorer_id" => "consumer-billing"})))

    assert why =~ "A-1"

    # No outcome row at all behind the ref (a bare receipt / a claim
    # with no verifier behind it): also refused.
    assert {:refused, _, ^m} = Checkpoint.land(m, ref, fixed_guard(:none))

    # A verifier fail and a partial are refused too.
    assert {:refused, _, ^m} = Checkpoint.land(m, ref, fixed_guard(outcome(%{"verdict" => "fail"})))
    assert {:refused, _, ^m} = Checkpoint.land(m, ref, fixed_guard(outcome(%{"verdict" => "partial"})))
    assert Machine.state(m) == "active"
    assert length(Machine.history(m)) == 1
  end

  test "land: a currents epoch never lands on bare existence-policy evidence; a non-currents node keeps it" do
    m = active_machine()
    assert {:refused, _, ^m} = Checkpoint.land(m, "ledger://receipts/anything", fixed_guard(:none, nil))

    other = Machine.new("other-graph/node-1", "node", "currents-tests")
    {:ok, other, _} = Machine.send(other, %{"type" => "ACTIVATE", "at" => @at})
    assert {:ok, landed, _record} = Checkpoint.land(other, "ledger://receipts/anything", fixed_guard(:none, nil))
    assert Machine.state(landed) == "landed"
  end

  # ----------------------------------------------------------------
  # Verify + land / block, and progress-in-receipts-not-state

  test "verify_and_land: a passing verification seeds verifier evidence and lands the epoch" do
    m = active_machine()
    opts = [receipt_id: "currents-ckpt-pass-1"] ++ memory_seams()

    assert {:ok, landed, result} = Checkpoint.verify_and_land(m, input(), opts)
    assert Machine.state(landed) == "landed"
    assert result["evidence_ref"] == "ledger://receipts/currents-ckpt-pass-1"
    assert result["verification"]["verdict"] == "pass"
    assert result["record"]["event"] == "LAND"
  end

  # F-78: a successful pure LAND consumes/revokes the held seed cap
  # (as BLOCK does) instead of stranding/discarding it — land/3's
  # pure Machine.send proof must not surface a spurious
  # seed_capability_error, and the landed result carries none.
  test "F-78: verify_and_land pass with a held seed cap lands with no seed_capability_error" do
    m = active_machine()
    seams = memory_seams()
    base_seed = Keyword.fetch!(seams, :seed_fun)
    cap_seed = fn receipt_id, verification -> {:ok, _ = base_seed.(receipt_id, verification); "held-seed-cap"} end
    opts = [receipt_id: "currents-ckpt-pass-cap"] ++ Keyword.merge(seams, seed_fun: cap_seed)

    assert {:ok, landed, result} = Checkpoint.verify_and_land(m, input(), opts)
    assert Machine.state(landed) == "landed"
    refute Map.has_key?(result, "seed_capability_error")
  end

  test "progress lives in receipts/registry rows, never in machine state" do
    m = active_machine()
    opts = [receipt_id: "currents-ckpt-pass-2"] ++ memory_seams()

    assert {:ok, landed, result} = Checkpoint.verify_and_land(m, input(), opts)

    # The machine context gained only the kernel's own evidenceRef —
    # no progress/checkpoint/consumer_seq field of any kind.
    assert Enum.sort(Map.keys(landed["context"])) ==
             ["evidenceRef", "history", "nodeId", "owner", "title"]

    refute Map.has_key?(landed["context"], "consumer_seq")
    refute Map.has_key?(landed["context"], "checkpoint")

    # The progress is in the verification detail (the receipt body)
    # and in the proven checkpoint registry row.
    assert result["verification"]["detail"]["observed_consumer_seq"] == 100
    assert result["verification"]["checkpoint"]["consumer_seq"] == 100
    assert result["verification"]["checkpoint"]["receipt_id"] == "currents-ckpt-pass-2"
  end

  test "verify_and_land: a gapped verification BLOCKs the epoch — held with origin, never failed, never landed" do
    m = active_machine()
    opts = [receipt_id: "currents-ckpt-fail-1"] ++ memory_seams()

    gapped =
      input(%{"claimed" => %{"stream_seq" => 490, "consumer_seq" => 90},
              "observed" => %{"stream_seq" => 490, "consumer_seq" => 90}})

    assert {:blocked, held, result} = Checkpoint.verify_and_land(m, gapped, opts)
    assert Machine.state(held) == "held"
    assert held["context"]["holdOrigin"] == "active"
    assert held["context"]["holdReason"] =~ "window-complete"
    assert result["record"]["event"] == "BLOCK"
    assert result["verification"]["verdict"] == "fail"

    # The block is a hold, not an end: RESUME returns to active and a
    # completed window verifies and lands.
    {:ok, resumed, _} = Machine.send(held, %{"type" => "RESUME", "at" => "2026-12-24T00:01:00.000Z"})
    assert Machine.state(resumed) == "active"

    opts2 = [receipt_id: "currents-ckpt-pass-3"] ++ memory_seams()
    assert {:ok, landed, _} = Checkpoint.verify_and_land(resumed, input(), opts2)
    assert Machine.state(landed) == "landed"
  end

  test "verify_and_land: a BLOCK out of a gate keeps the gate question and the gated origin" do
    m = active_machine()
    {:ok, gated, _} = Machine.send(m, %{"type" => "GATE", "question" => "admit consumer?", "at" => "2026-12-24T00:00:30.000Z"})

    opts = [receipt_id: "currents-ckpt-fail-gated"] ++ memory_seams()

    gapped =
      input(%{"claimed" => %{"stream_seq" => 490, "consumer_seq" => 90},
              "observed" => %{"stream_seq" => 490, "consumer_seq" => 90}})

    assert {:blocked, held, _result} = Checkpoint.verify_and_land(gated, gapped, opts)
    assert held["context"]["holdOrigin"] == "gated"
    assert held["context"]["gateQuestion"] == "admit consumer?"

    {:ok, back, _} = Machine.send(held, %{"type" => "RESUME", "at" => "2026-12-24T00:02:00.000Z"})
    assert Machine.state(back) == "gated"
  end

  test "F-1/F-4: '>' requires a token; negative sequences never pass" do
    refute Checkpoint.subject_matches_pattern?("orders", "orders.>")
    refute Checkpoint.subject_matches_pattern?("", ">")
    refute Checkpoint.subject_matches_pattern?("orders..events", "orders.>")
    assert Checkpoint.subject_matches_pattern?("orders.events", "orders.>")
    assert Checkpoint.subject_matches_pattern?("orders.events.v1", "orders.>")

    v =
      Checkpoint.verify(
        input(%{
          "window_start" => -1,
          "window_end" => -1,
          "claimed" => %{"stream_seq" => -5, "consumer_seq" => -1},
          "observed" => %{"stream_seq" => -5, "consumer_seq" => -1}
        })
      )

    assert v["verdict"] == "fail"
    assert v["checkpoint"] == nil
  end

  test "F-41/F-45/F-49: disabled seed fails closed; extra seq keys fail; policy failure does not downgrade" do
    v = Checkpoint.verify(input(%{"receipt_id" => "r-f41"}))
    assert {:error, :ledger_disabled} = Checkpoint.seed_evidence("r-f41", v, @node)

    junk = input(%{"claimed" => %{"stream_seq" => 500, "consumer_seq" => 100, "junk" => 1}, "observed" => %{"stream_seq" => 500, "consumer_seq" => 100, "junk" => 1}})
    assert Checkpoint.verify(junk)["verdict"] == "fail"
    assert "claimed-matches-observed" in Checkpoint.verify(junk)["failing"]

    m = active_machine()
    raising = [resolve_fun: fn _ -> {:ok, "x"} end, policy_fun: fn _ -> raise "down" end, outcome_fun: fn _ -> :none end]
    assert {:refused, _, ^m} = Checkpoint.land(m, "ledger://receipts/x", raising)
  end

  test "F-98/F-99/F-100: zero genesis fails verify; trailing-dot subject fails; integral-float detail reverifies" do
    zero = Checkpoint.verify(input(%{"window_end" => 0, "claimed" => %{"stream_seq" => 0, "consumer_seq" => 0}, "observed" => %{"stream_seq" => 0, "consumer_seq" => 0}}))
    assert zero["verdict"] == "fail"
    assert "checkpoint-monotonicity" in zero["failing"]

    dotted = Checkpoint.verify(input(%{"stream_subject" => "orders."}))
    assert dotted["verdict"] == "fail"
    assert "target-binding" in dotted["failing"]

    v = Checkpoint.verify(input(%{"receipt_id" => "r-float"}))
    floated = %{v | "detail" => Map.new(v["detail"], fn {k, val} -> {k, if(is_integer(val), do: val * 1.0, else: val)} end)}
    assert :ok = Checkpoint.reverify_evidence(floated, "r-float", nil)
  end

  test "round-2 F-4/F-5: raising resolve/checkpoint seams refuse closed; non-encodable detail rejected pre-write" do
    m = active_machine()

    assert {:refused, _, ^m} =
             Checkpoint.land(m, "ledger://receipts/x", resolve_fun: fn _ -> raise "down" end)

    opts =
      [receipt_id: "currents-ckpt-r2f4"]
      |> Keyword.merge(memory_seams())
      |> Keyword.put(:checkpoint_fun, fn _ -> raise "down" end)

    assert {:refused, _, ^m} = Checkpoint.verify_and_land(m, input(), opts)

    v =
      Checkpoint.verify(
        input(%{"claimed" => %{"stream_seq" => {:bad, 1}, "consumer_seq" => self()}})
      )

    assert {:error, :evidence_detail_not_encodable} = Checkpoint.seed_evidence("r-r2f5", v, @node)
  end

  test "round-3 F-8/F-9: '@'/'=' segments rejected; binary sequences rejected at registry insert like verify" do
    refute OmegaHost.EventCurrents.Registry.valid_segment?("x@consumer_seq=9")
    refute OmegaHost.EventCurrents.Registry.valid_segment?("a=b")
    assert OmegaHost.EventCurrents.Registry.valid_segment?("billing-1")

    row =
      OmegaHost.EventCurrents.Registry.checkpoint_row(%{
        "epoch_node_id" => @node,
        "subscription" => "sub-billing",
        "stream_seq" => "100",
        "consumer_seq" => 100,
        "receipt_id" => "r-bin"
      })

    assert {:error, {:invalid_integer, :stream_seq}} = OmegaHost.EventCurrents.Registry.insert_checkpoint(row)
    assert {:error, {:invalid_integer, :consumer_seq}} =
             OmegaHost.EventCurrents.Registry.insert_checkpoint(%{row | "stream_seq" => 500, "consumer_seq" => "100"})

    # F-23: with the ledger disabled Driver delegates to normal
    # resolution (unresolvable here) instead of collapsing to unbound.
    assert {:refused, why} =
             OmegaHost.Continuum.Driver.transition(@node, %{"type" => "LAND", "evidenceRef" => "ledger://receipts/r-bin"})

    assert why =~ "evidence ref does not resolve"

    # F-37: unreadable outcome ({:error,_}) never lands a currents epoch.
    m2 = active_machine()
    assert {:refused, _, ^m2} = Checkpoint.land(m2, "ledger://receipts/currents-ckpt-x", fixed_guard({:error, :ledger_disabled}, nil))

    # F-41: snake_case evidence_ref cannot bypass the Driver pre-check.
    assert {:refused, _} = OmegaHost.Continuum.Driver.transition(@node, %{"type" => "LAND", "evidence_ref" => "ledger://receipts/r-bin"})
    assert Checkpoint.verify(input(%{"claimed" => %{"stream_seq" => "100", "consumer_seq" => 100}}))["verdict"] == "fail"
    # F-54: a non-epoch currents node never LANDs (Checkpoint.land layer).
    sub = Machine.new("event-currents/orders/sub-billing", "subscription: sub-billing", "currents-tests")
    {:ok, sub, _} = Machine.send(sub, %{"type" => "ACTIVATE", "at" => @at})
    assert {:refused, land_why, ^sub} = Checkpoint.land(sub, "ledger://receipts/currents-ckpt-x", fixed_guard(outcome(%{})))
    assert land_why =~ "only epoch nodes LAND"
  end

  test "F-62: fail outcome on existence-policy graph is refused when an outcome row exists" do
    m = active_machine()
    opts = fixed_guard(outcome(%{"verdict" => "fail"}), nil)
    assert {:refused, _, ^m} = Checkpoint.land(m, "ledger://receipts/currents-ckpt-x", opts)
  end

  test "F-55: seed_capability is nil for unknown receipt; rollback/2 needs a capability live" do
    assert Checkpoint.seed_capability("no-such-receipt") == nil
  end

  test "F-76: an arbitrary caller-supplied fun is not a trusted observer" do
    refute Checkpoint.trusted_observer?(fn _ -> %{} end)
    refute Checkpoint.trusted_observer?(nil)
  end

  test "round-1 F-1/F-3: a seeded-but-unlanded row is never a proven predecessor; caller funs are not live credentials" do
    alias OmegaHost.EventCurrents.Registry

    row = %{
      "epoch_node_id" => "event-currents/orders-r1f1/epoch-consumerx-1",
      "subscription" => "event-currents/orders-r1f1/sub-consumerx",
      "stream_seq" => 10,
      "consumer_seq" => 10,
      "receipt_id" => "currents-ckpt-r1f1-unlanded"
    }

    refute Registry.landed?(row["epoch_node_id"])
    refute Registry.proven_predecessor?(row)
    # An external MFA fun a caller constructs itself is copyable and
    # is not, by presentation alone, the independent observer.
    refute Checkpoint.trusted_observer?(&Checkpoint.verify/1)
  end

  test "F-1/F-2/F-3/F-12: invalid segments, stream_seq-less predecessor, non-genesis window, float seqs all fail" do
    assert Checkpoint.epoch_parts("event-currents/a%/epoch-x-1") == nil
    assert Checkpoint.epoch_parts("event-currents/../epoch-x-1") == nil
    assert Checkpoint.epoch_parts("event-currents/orders/epoch-bad%-1") == nil
    assert {:refused, _} = Checkpoint.monotonicity_check(nil, 500, 600)
    assert {:refused, _} = Checkpoint.monotonicity_check(%{"consumer_seq" => 100}, 100, 140)
    v = Checkpoint.verify(input(%{"previous" => %{"consumer_seq" => 100}, "window_start" => 100, "window_end" => 140, "claimed" => %{"stream_seq" => 640, "consumer_seq" => 140}, "observed" => %{"stream_seq" => 640, "consumer_seq" => 140}}))
    assert v["verdict"] == "fail"
    assert "integer-sequences" in v["failing"]
    vf = Checkpoint.verify(input(%{"claimed" => %{"stream_seq" => 500.0, "consumer_seq" => 100.0}, "observed" => %{"stream_seq" => 500.0, "consumer_seq" => 100.0}}))
    assert vf["verdict"] == "fail"
  end
end
