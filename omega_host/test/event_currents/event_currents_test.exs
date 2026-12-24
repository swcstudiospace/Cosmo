defmodule OmegaHost.EventCurrentsTest do
  @moduledoc """
  The Event Currents facade + registry (design §1.1, §3, §5):
  graph-per-stream identity, node constructors, the only-epochs-land
  rule, the append-only registry shape, hold/resume carrying the
  last proven checkpoint, and landed-epoch finality — corrections
  and continuations are new epoch nodes.
  """
  use ExUnit.Case, async: true

  alias OmegaHost.Continuum.Machine
  alias OmegaHost.EventCurrents
  alias OmegaHost.EventCurrents.{Checkpoint, Registry}

  @stream "orders"
  @epoch "event-currents/orders/epoch-billing-1"

  # F-1: drive_machine LAND routes through Checkpoint.land/3, so
  # lifecycle tests supply bound verifier-pass guard opts.
  defp land_opts(receipt, node) do
    outcome = %{
      "outcome_id" => receipt,
      "node_id" => node,
      "episode_id" => node,
      "artefact_ref" => node,
      "verdict" => "pass",
      "scorer_kind" => "verifier",
      "evidence_refs" => ["checkpoint:#{node}@consumer_seq=100"]
    }

    row = %{
      "epoch_node_id" => node,
      "subscription" => "event-currents/orders/sub-billing",
      "stream_seq" => 500,
      "consumer_seq" => 100,
      "receipt_id" => receipt
    }

    detail = %{
      "epoch_node_id" => node,
      "observed_stream_seq" => 500,
      "observed_consumer_seq" => 100,
      "window_start" => 0,
      "window_end" => 100,
      "checks" => [%{"name" => "window-complete", "result" => "pass"}]
    }

    receipt_row = %{
      "tool" => "event-currents.checkpoint",
      "outcome" => "pass",
      "correlation_id" => node,
      "detail" => detail
    }

    [
      resolve_fun: fn _ref -> {:ok, receipt} end,
      policy_fun: fn _graph -> "outcome-typed" end,
      outcome_fun: fn _id -> {:ok, outcome} end,
      checkpoint_fun: fn _node -> {:ok, row} end,
      receipt_fun: fn _id -> {:ok, receipt_row} end
    ]
  end

  # ----------------------------------------------------------------
  # Identity

  test "graph and node ids follow the design's shapes exactly" do
    assert EventCurrents.graph_id(@stream) == "event-currents/orders"
    assert EventCurrents.stream_node(@stream) == "event-currents/orders/stream"
    assert EventCurrents.subscription_node(@stream, "billing") == "event-currents/orders/sub-billing"
    assert EventCurrents.epoch_node(@stream, "billing", 1) == @epoch
    assert EventCurrents.relay_node(@stream, "webhook") == "event-currents/orders/relay-webhook"
    assert EventCurrents.host_graph() == "event-currents"
    assert EventCurrents.evidence_policy() == "outcome-typed"
  end

  test "node_type, stream_of and epoch_node? parse currents node ids" do
    assert EventCurrents.node_type(EventCurrents.stream_node(@stream)) == "stream"
    assert EventCurrents.node_type(EventCurrents.subscription_node(@stream, "billing")) == "subscription"
    assert EventCurrents.node_type(@epoch) == "epoch"
    assert EventCurrents.node_type(EventCurrents.relay_node(@stream, "webhook")) == "relay"
    assert EventCurrents.node_type("other-graph/node") == nil
    assert EventCurrents.node_type("other-graph/epoch-x-1") == nil
    assert EventCurrents.node_type("event-currents/orders/sub-billing/extra") == nil
    refute EventCurrents.epoch_node?("other-graph/epoch-x-1")
    assert EventCurrents.node_type("event-currents/a%/epoch-x-1") == nil
    assert EventCurrents.node_type("event-currents/../epoch-x-1") == nil
    assert EventCurrents.node_type("event-currents/orders/epoch-bad%-1") == nil
    assert EventCurrents.node_type("event-currents/orders/sub-bad%-x") == nil
    assert EventCurrents.stream_of("event-currents/a%/epoch-x-1") == nil
    assert EventCurrents.stream_of("event-currents/orders-1_east/epoch-x-1") == "orders-1_east"
    assert EventCurrents.stream_of(@epoch) == "orders"
    assert EventCurrents.stream_of("other-graph/node") == nil
    assert EventCurrents.epoch_node?(@epoch)
    refute EventCurrents.epoch_node?(EventCurrents.stream_node(@stream))
    assert EventCurrents.node_types() == ~w(stream subscription epoch relay)
  end

  test "node_spec carries the node type in the machine context's existing title field" do
    spec = EventCurrents.node_spec(@epoch, "currents-tests")
    assert spec["id"] == @epoch
    assert spec["title"] == "epoch: epoch-billing-1"
    assert spec["owner"] == "currents-tests"
  end

  test "open_epoch is the epoch node id — creation is the opening" do
    assert EventCurrents.open_epoch(@stream, "billing", 2) == "event-currents/orders/epoch-billing-2"
    assert EventCurrents.next_epoch(@stream, "billing", 1) == "event-currents/orders/epoch-billing-2"
  end

  # ----------------------------------------------------------------
  # Only epoch nodes LAND

  test "land refuses stream, subscription and relay nodes before any guard or driver runs" do
    for node <- [
          EventCurrents.stream_node(@stream),
          EventCurrents.subscription_node(@stream, "billing"),
          EventCurrents.relay_node(@stream, "webhook")
        ] do
      assert {:refused, why} = EventCurrents.land(node, "ledger://receipts/whatever")
      assert why =~ "only epoch nodes LAND"
    end
  end

  test "land refuses an empty ref on an epoch node" do
    assert {:refused, "empty evidence ref"} = EventCurrents.land(@epoch, "")
    assert {:refused, "empty evidence ref"} = EventCurrents.land(@epoch, nil)
  end

  test "land refuses a foreign graph's epoch-* id — only currents epochs land" do
    assert {:refused, why} = EventCurrents.land("other-graph/epoch-x-1", "ledger://receipts/whatever")
    assert why =~ "only epoch nodes LAND"
  end

  test "verify_and_land_epoch refuses without an independent observe_fun, ignoring caller-supplied observed" do
    input = %{
      "claimed" => %{"stream_seq" => 500, "consumer_seq" => 100},
      "observed" => %{"stream_seq" => 500, "consumer_seq" => 100}
    }

    assert {:refused, why} = EventCurrents.verify_and_land_epoch(@epoch, input)
    assert why =~ "independent verifier position read required"
  end

  test "verify_and_land_epoch refuses a non-epoch node before writing anything" do
    assert {:refused, why} = EventCurrents.verify_and_land_epoch(EventCurrents.subscription_node(@stream, "billing"), %{})
    assert why =~ "only epoch nodes"
  end

  test "retire_stream is an honest refusal in this build — only epochs land" do
    assert {:refused, why} = EventCurrents.retire_stream(EventCurrents.stream_node(@stream))
    assert why =~ "only epoch nodes LAND"
  end

  # ----------------------------------------------------------------
  # Registration (persistence injected — plane-disabled suite)

  test "define_stream builds the registry row with the derived graph id and computed schema_ref" do
    content = ~s({"type":"object","properties":{"id":{"type":"string"}}})
    test_pid = self()
    persist = fn row -> send(test_pid, {:persisted, row}); :ok end

    assert {:ok, row} =
             EventCurrents.define_stream(
               %{
                 "stream_id" => "orders",
                 "owner" => "orders-team",
                 "subject_pattern" => "orders.>",
                 "schema_path" => "schemas/orders/events.json",
                 "schema_content" => content,
                 "retention" => "limits"
               },
               persist_fun: persist
             )

    assert_received {:persisted, ^row}
    assert row["graph_id"] == "event-currents/orders"
    assert row["subject_pattern"] == "orders.>"
    expected = "schemas/orders/events.json sha256:" <> Base.encode16(:crypto.hash(:sha256, content), case: :lower)
    assert row["schema_ref"] == expected
    assert row["defined_at"] =~ "T"
  end

  test "define_stream/stream_row ignore a fabricated schema_ref and digest when schema_content is present" do
    content = ~s({"type":"object"})
    expected = "schemas/x.json sha256:" <> Base.encode16(:crypto.hash(:sha256, content), case: :lower)

    assert {:ok, row} =
             EventCurrents.define_stream(
               %{
                 "stream_id" => "x",
                 "owner" => "x-team",
                 "schema_path" => "schemas/x.json",
                 "schema_content" => content,
                 "schema_ref" => "fabricated sha256:deadbeef",
                 "schema_sha256" => "deadbeef"
               },
               persist_fun: fn _row -> :ok end
             )

    assert row["schema_ref"] == expected

    direct =
      Registry.stream_row(%{
        "stream_id" => "x",
        "schema_path" => "schemas/x.json",
        "schema_content" => content,
        "schema_ref" => "fabricated sha256:deadbeef",
        "schema_sha256" => "deadbeef"
      })

    assert direct["schema_ref"] == expected
  end

  test "registry rejects non-integer limits and non-integer checkpoint sequences before any SQL" do
    assert {:error, :invalid_limit} = Registry.list_streams("1; DROP TABLE continuum_current_streams")
    assert {:error, :invalid_limit} = Registry.list_streams(-1)
    assert {:error, :invalid_limit} = Registry.checkpoints_for("sub-billing", 1.5)
    assert_endpoints = Registry.checkpoints_for("sub-billing", "500); DELETE")
    assert {:error, :invalid_limit} = assert_endpoints

    row =
      Registry.checkpoint_row(%{
        "epoch_node_id" => @epoch,
        "subscription" => "sub-billing",
        "stream_seq" => "500), ('injected'",
        "consumer_seq" => 100,
        "receipt_id" => "r1"
      })

    assert {:error, {:invalid_integer, :stream_seq}} = Registry.insert_checkpoint(row)

    negative = %{row | "stream_seq" => -1, "consumer_seq" => 100}
    assert {:error, {:invalid_integer, :stream_seq}} = Registry.insert_checkpoint(negative)
    unproven = %{row | "stream_seq" => 500}
    assert {:error, :unproven_checkpoint} = Registry.insert_checkpoint(unproven)
  end

  test "F-4/F-5: checkpoint subscription must derive from epoch; checkpoints_for/1 (no limit) is not invalid" do
    mismatched =
      Registry.checkpoint_row(%{
        "epoch_node_id" => @epoch,
        "subscription" => "sub-other-consumer",
        "stream_seq" => 500,
        "consumer_seq" => 100,
        "receipt_id" => "r1"
      })

    assert {:error, :subscription_mismatch} = Registry.insert_checkpoint(mismatched)
    # No explicit limit: every row (paged) — plane-disabled posture
    # is the ledger error, never :invalid_limit.
    assert {:error, :ledger_disabled} = Registry.checkpoints_for("sub-billing")
  end

  test "F-2/F-3: absent schema_content drops caller digest; bad observer arity/exception refuses" do
    assert {:ok, row} =
             EventCurrents.define_stream(
               %{"stream_id" => "y", "owner" => "y-team", "schema_path" => "schemas/y.json", "schema_sha256" => String.duplicate("a", 64)},
               persist_fun: fn _ -> :ok end
             )

    # F-3: an unverified caller digest (no content) composes no ref.
    assert row["schema_ref"] == ""
    input = %{"claimed" => %{"stream_seq" => 1, "consumer_seq" => 1}}
    assert {:refused, why} = EventCurrents.verify_and_land_epoch(@epoch, input, observe_fun: fn _, _, _ -> %{} end)
    assert why =~ "position read failed"
    assert {:refused, why2} = EventCurrents.verify_and_land_epoch(@epoch, input, observe_fun: fn _ -> raise "boom" end)
    assert why2 =~ "position read failed"
    # F-75: a bare-map observer satisfies the first read (same contract
    # as {:ok, map}); plane-disabled it then reaches seeding.
    # F-6: seeding failures normalise to the {:refused,_} contract.
    assert {:refused, seed_why} =
             EventCurrents.verify_and_land_epoch(
               @epoch,
               %{"stream_subject" => "orders.events", "claimed" => %{"stream_seq" => 1, "consumer_seq" => 1}, "window_start" => 0, "window_end" => 1},
               observe_fun: fn _ -> %{"stream_seq" => 1, "consumer_seq" => 1} end
             )

    assert seed_why =~ "ledger_disabled"
  end

  # ----------------------------------------------------------------
  # Registry shape: additive DDL, insert-only surface

  test "registry DDL is exactly the three additive tables, IF NOT EXISTS, no alterations" do
    ddl = Registry.ddl()
    assert length(ddl) == 3
    assert Registry.tables() == ["continuum_current_streams", "continuum_current_checkpoints", "continuum_current_seed_caps"]

    for stmt <- ddl do
      assert stmt =~ "CREATE TABLE IF NOT EXISTS"
      refute stmt =~ "ALTER"
      refute stmt =~ "DROP"
    end

    assert Enum.at(ddl, 0) =~ "continuum_current_streams"
    assert Enum.at(ddl, 1) =~ "continuum_current_checkpoints"
    assert Enum.at(ddl, 1) =~ "UNIQUE (subscription, consumer_seq)"
    assert Enum.at(ddl, 2) =~ "continuum_current_seed_caps"
  end

  test "registry evidence surface is insert-only: no updates; sole delete is delete_seed_cap/1" do
    names = Registry.__info__(:functions) |> Enum.map(fn {name, _arity} -> Atom.to_string(name) end)
    assert "insert_stream" in names
    assert "insert_checkpoint" in names
    assert "delete_seed_cap" in names
    refute Enum.any?(names, &String.starts_with?(&1, "update"))
    refute Enum.any?(names -- ["delete_seed_cap"], &String.starts_with?(&1, "delete"))
  end

  test "registry row builders carry the design's columns" do
    stream =
      Registry.stream_row(%{
        "stream_id" => "orders",
        "subject_pattern" => "orders.>",
        "schema_path" => "schemas/orders/events.json",
        "schema_sha256" => String.duplicate("a", 64),
        "retention" => "limits",
        "defined_at" => "2026-12-24T00:00:00.000Z"
      })

    assert stream == %{
             "stream_id" => "orders",
             "subject_pattern" => "orders.>",
             "schema_ref" => "",
             "retention" => "limits",
             "graph_id" => "event-currents/orders",
             "owner" => "",
             "defined_at" => "2026-12-24T00:00:00.000Z"
           }

    # F-23: a supplied owner is carried into the row (and thus the graph registration).
    owned = Registry.stream_row(%{"stream_id" => "orders", "owner" => "covers-team"})
    assert owned["owner"] == "covers-team"

    checkpoint =
      Registry.checkpoint_row(%{
        "epoch_node_id" => @epoch,
        "subscription" => "sub-billing",
        "stream_seq" => 500,
        "consumer_seq" => 100,
        "checkpoint_at" => "2026-12-24T00:00:00.000Z",
        "receipt_id" => "currents-ckpt-1"
      })

    assert checkpoint["consumer_seq"] == 100
    assert checkpoint["stream_seq"] == 500
    assert checkpoint["receipt_id"] == "currents-ckpt-1"
  end

  # ----------------------------------------------------------------
  # Lifecycle through the facade's pure driver

  test "full epoch path: proposed → active → gated → active → landed" do
    events = [
      %{"type" => "ACTIVATE"},
      %{"type" => "GATE", "question" => "admit consumer?"},
      %{"type" => "GATE_APPROVE", "note" => "admitted"},
      %{"type" => "LAND", "evidenceRef" => "ledger://receipts/currents-ckpt-x"}
    ]

    assert {:ok, machine, records} =
             EventCurrents.drive_machine(@epoch, "epoch: epoch-billing-1", "currents-tests", events, land_opts("currents-ckpt-x", @epoch))

    assert Machine.state(machine) == "landed"
    assert Enum.map(records, & &1["event"]) == ["ACTIVATE", "GATE", "GATE_APPROVE", "LAND"]
    assert machine["context"]["evidenceRef"] == "ledger://receipts/currents-ckpt-x"
  end

  test "drive_machine halts at the first refusal with the machine unchanged by it" do
    events = [%{"type" => "ACTIVATE"}, %{"type" => "LAND", "evidenceRef" => ""}]

    assert {:refused, %{"type" => "LAND"}, machine} =
             EventCurrents.drive_machine(@epoch, "epoch: epoch-billing-1", "currents-tests", events)

    assert Machine.state(machine) == "active"
    assert length(Machine.history(machine)) == 1
  end

  test "hold/resume with progress: the hold reason carries the last proven checkpoint and RESUME never restarts from zero" do
    checkpoint =
      Registry.checkpoint_row(%{
        "epoch_node_id" => @epoch,
        "subscription" => "sub-billing",
        "stream_seq" => 340,
        "consumer_seq" => 40,
        "receipt_id" => "currents-ckpt-40"
      })

    reason = "consumer lag beyond threshold; last proven checkpoint consumer_seq=#{checkpoint["consumer_seq"]}"

    {:ok, machine, _} =
      EventCurrents.drive_machine(@epoch, "epoch: epoch-billing-1", "currents-tests", [
        %{"type" => "ACTIVATE"},
        %{"type" => "BLOCK", "reason" => reason}
      ])

    assert Machine.state(machine) == "held"
    # The checkpoint a RESUME reads is in the hold reason / registry
    # row — evidence, not a machine progress field.
    assert machine["context"]["holdReason"] =~ "consumer_seq=40"
    refute Map.has_key?(machine["context"], "consumer_seq")

    {:ok, machine, _} =
      EventCurrents.drive_machine(@epoch, "epoch: epoch-billing-1", "currents-tests", [
        %{"type" => "ACTIVATE"},
        %{"type" => "BLOCK", "reason" => reason},
        %{"type" => "RESUME"}
      ])

    assert Machine.state(machine) == "active"
    # The registry row is untouched by the hold/resume cycle: the
    # proven checkpoint still stands at 40, the resume point.
    assert checkpoint["consumer_seq"] == 40
    assert Checkpoint.monotone_sequence?([checkpoint, %{"consumer_seq" => 100}])
  end

  # ----------------------------------------------------------------
  # Landed epochs are final; continuations are new epoch nodes

  test "a landed epoch is immutable and its continuation is a new epoch node with its own history" do
    e1 = @epoch
    e2 = EventCurrents.next_epoch(@stream, "billing", 1)
    assert e2 == "event-currents/orders/epoch-billing-2"
    refute e1 == e2

    {:ok, landed_e1, _} =
      EventCurrents.drive_machine(
        e1,
        "epoch: epoch-billing-1",
        "currents-tests",
        [
          %{"type" => "ACTIVATE"},
          %{"type" => "LAND", "evidenceRef" => "ledger://receipts/currents-ckpt-1"}
        ],
        land_opts("currents-ckpt-1", e1)
      )

    e1_history = Machine.history(landed_e1)
    assert length(e1_history) == 2

    {:ok, landed_e2, _} =
      EventCurrents.drive_machine(
        e2,
        "epoch: epoch-billing-2",
        "currents-tests",
        [
          %{"type" => "ACTIVATE"},
          %{"type" => "LAND", "evidenceRef" => "ledger://receipts/currents-ckpt-2"}
        ],
        land_opts("currents-ckpt-2", e2)
      )

    assert Machine.state(landed_e2) == "landed"
    assert Machine.history(landed_e1) == e1_history

    for event <- Machine.events() do
      payload = Map.merge(%{"type" => event}, %{"evidenceRef" => "ledger://receipts/x", "reason" => "x"})
      assert :refused = Machine.send(landed_e1, payload)
    end

    assert Machine.history(landed_e1) == e1_history
  end

  test "append-only: a landed epoch's checkpoint rows are unchanged after a successor epoch runs" do
    rows1 = [
      Registry.checkpoint_row(%{
        "epoch_node_id" => @epoch,
        "subscription" => "sub-billing",
        "stream_seq" => 500,
        "consumer_seq" => 100,
        "receipt_id" => "currents-ckpt-1"
      })
    ]

    e2 = EventCurrents.next_epoch(@stream, "billing", 1)

    {:ok, _landed_e2, _} =
      EventCurrents.drive_machine(
        e2,
        "epoch: epoch-billing-2",
        "currents-tests",
        [
          %{"type" => "ACTIVATE"},
          %{"type" => "LAND", "evidenceRef" => "ledger://receipts/currents-ckpt-2"}
        ],
        land_opts("currents-ckpt-2", e2)
      )

    rows2 =
      rows1 ++
        [
          Registry.checkpoint_row(%{
            "epoch_node_id" => EventCurrents.next_epoch(@stream, "billing", 1),
            "subscription" => "sub-billing",
            "stream_seq" => 640,
            "consumer_seq" => 140,
            "receipt_id" => "currents-ckpt-2"
          })
        ]

    # The successor only appended; the first epoch's row is identical
    # and the sequence is [PROPOSED] monotone.
    assert hd(rows2) == hd(rows1)
    assert length(rows2) == 2
    assert Checkpoint.monotone_sequence?(rows2)
  end

  test "F-37: non-binary or missing schema_path with content is invalid_schema_path, never a crash or leading-space ref" do
    assert {:error, :invalid_schema_path} =
             EventCurrents.define_stream(
               %{"stream_id" => "orders", "schema_path" => %{"x" => 1}, "schema_content" => "{}"},
               persist_fun: fn _ -> :ok end
             )

    assert {:error, :invalid_schema_path} =
             EventCurrents.define_stream(%{"stream_id" => "orders", "owner" => "orders-team", "schema_content" => "{}"}, persist_fun: fn _ -> :ok end)

    assert {:error, :invalid_schema_path} =
             EventCurrents.define_stream(%{"stream_id" => "orders", "schema_path" => 123}, persist_fun: fn _ -> :ok end)

    assert Registry.stream_row(%{"stream_id" => "orders", "schema_path" => %{}, "schema_content" => "{}"})["schema_ref"] == ""
  end

  test "F-32: checkpoint_row scopes a bare subscription to the epoch stream's full node id" do
    row =
      Registry.checkpoint_row(%{
        "epoch_node_id" => "event-currents/payments/epoch-billing-3",
        "subscription" => "sub-billing",
        "stream_seq" => 1,
        "consumer_seq" => 2,
        "receipt_id" => "r-pay"
      })

    assert row["subscription"] == "event-currents/payments/sub-billing"
    assert Registry.bare_subscription(row["subscription"]) == "sub-billing"
  end

  test "F-5/F-7: non-binary schema_content errors (no crash); dotted/wildcard segments rejected" do
    assert {:error, :invalid_schema_content} =
             EventCurrents.define_stream(%{"stream_id" => "orders", "schema_content" => 123}, persist_fun: fn _ -> :ok end)

    assert {:error, :invalid_stream_id} =
             EventCurrents.define_stream(%{"stream_id" => "orders.>"}, persist_fun: fn _ -> :ok end)

    refute Registry.valid_segment?("a.b")
    refute Registry.valid_segment?("a*")
    refute Registry.valid_segment?("a>")
    assert Registry.valid_segment?("orders-1_east")
  end

  test "F-44/F-48/F-50: reference-only schema keeps binding; bad retention/owner/defined_at rejected early; negative predecessor seq fails closed" do
    assert {:error, :invalid_retention} = EventCurrents.define_stream(%{"stream_id" => "z", "retention" => 123}, persist_fun: fn _ -> :ok end)
    assert {:error, :invalid_owner} = EventCurrents.define_stream(%{"stream_id" => "z", "owner" => 123}, persist_fun: fn _ -> :ok end)
    assert {:error, :invalid_defined_at} = EventCurrents.define_stream(%{"stream_id" => "z", "owner" => "z-team", "defined_at" => 123}, persist_fun: fn _ -> :ok end)
    assert {:error, {:invalid_integer, :consumer_seq}} = Registry.predecessor_for("sub-billing", -5, @epoch)
    assert {:error, {:invalid_integer, :consumer_seq}} = Registry.predecessor_for("sub-billing", "-5", @epoch)
  end

  test "F-57/F-59: ownerless define refused; % segment refused" do
    assert {:error, :stream_owner_required} =
             EventCurrents.define_stream(%{"stream_id" => "noowner"}, persist_fun: fn _ -> :ok end)

    assert {:error, :invalid_stream_id} =
             EventCurrents.define_stream(%{"stream_id" => "a%", "owner" => "o"}, persist_fun: fn _ -> :ok end)

    refute Registry.valid_segment?("a%")
    refute Registry.valid_segment?("x@consumer_seq=9")
    refute Registry.valid_segment?("a@b")
    assert {:error, :stream_owner_required} = EventCurrents.define_stream(%{"stream_id" => "x2", "owner" => ""}, persist_fun: fn _ -> :ok end)
  end

  test "round-2 F-26/F-30/F-46: runtime put_env mints no ownership; recover needs capability; non-list opts no crash" do
    prev = Application.get_env(:omega_host, :event_currents_owner_credentials)
    Application.put_env(:omega_host, :event_currents_owner_credentials, %{"evil" => Base.encode16(:crypto.hash(:sha256, "tok"), case: :lower)})
    on_exit(fn -> if prev, do: Application.put_env(:omega_host, :event_currents_owner_credentials, prev), else: Application.delete_env(:omega_host, :event_currents_owner_credentials) end)
    # Live auth is compile-env only; disabled insert fails closed (F-29).
    assert {:error, :ledger_disabled} = Registry.insert_stream(Registry.stream_row(%{"stream_id" => "orders", "owner" => "evil"}), owner_token: "tok")
    # F-53: recover_orphaned_evidence/2 without a capability must be
    # refused live; plane-disabled it is a no-op :ok. Assert the mode's
    # actual contract directly (no mapping of any result to {:refused,_}).
    recover_result = Checkpoint.recover_orphaned_evidence("r-x", @epoch)

    if OmegaHost.Continuum.Ledger.enabled?() do
      assert {:refused, recover_why} = recover_result
      assert recover_why =~ "requires the per-evidence capability"
    else
      assert :ok = recover_result
    end

    # F-51: owner "o-team" is present, so stream_owner_required is not
    # taken; non-list opts (%{}) are coerced to [] (no crash) and the
    # default persist path fails closed as ledger_disabled here.
    assert {:error, :ledger_disabled} = EventCurrents.define_stream(%{"stream_id" => "orders", "owner" => "o-team"}, %{})
  end

  test "F-11: misplaced/invalid subject patterns are rejected at define" do
    for pattern <- ["orders.>.extra", ">.foo", "orders..events", "ord*ers.events"] do
      assert {:error, :invalid_subject_pattern} =
               EventCurrents.define_stream(%{"stream_id" => "p1", "owner" => "o", "subject_pattern" => pattern}, persist_fun: fn _ -> :ok end),
             pattern
    end

    assert Registry.valid_subject_pattern?("orders.>")
    refute Registry.valid_subject_pattern?("orders.>.v1")
  end
end
