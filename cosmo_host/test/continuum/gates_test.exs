defmodule CosmoHost.Continuum.GatesTest do
  use ExUnit.Case, async: true

  alias CosmoHost.Continuum.{Gates, Machine}

  @at "2026-12-23T00:00:00.000Z"

  defp send!(machine, event) do
    {:ok, machine, record} = Machine.send(machine, Map.put_new(event, "at", @at))
    {machine, record}
  end

  defp gated_machine(extra \\ %{}) do
    {m, _} = send!(Machine.new("g/gate", "t", "owner-1"), %{"type" => "ACTIVATE"})

    event =
      Map.merge(
        %{"type" => "GATE", "question" => "proceed?", "gateOwner" => "ove"},
        extra
      )

    {m, _} = send!(m, event)
    m
  end

  # ----------------------------------------------------------------
  # Pure decisions

  test "record reads the whole gate; expired? judges only a declared expiry" do
    m =
      gated_machine(%{
        "gateExpiresAt" => "2026-12-23T01:00:00.000Z",
        "gateSubject" => "g/subject"
      })

    assert Gates.record(m) == %{
             "question" => "proceed?",
             "owner" => "ove",
             "expires_at" => "2026-12-23T01:00:00.000Z",
             "subject" => "g/subject"
           }

    {:ok, before, _} = DateTime.from_iso8601("2026-12-23T00:59:59.000Z")
    {:ok, at, _} = DateTime.from_iso8601("2026-12-23T01:00:00.000Z")
    refute Gates.expired?(m, before)
    assert Gates.expired?(m, at)

    # No declared expiry: never expired, however late it gets.
    m2 = gated_machine()
    {:ok, far_future, _} = DateTime.from_iso8601("2036-12-23T01:00:00.000Z")
    refute Gates.expired?(m2, far_future)
  end

  test "subject fate: landed and retired are gone; alive, unreadable and absent are not" do
    m = gated_machine(%{"gateSubject" => "g/subject"})

    assert {:landed, "g/subject"} =
             Gates.subject_fate(m, subject_state: fn _ -> {:ok, "landed"} end)

    assert {:retired, "g/subject"} =
             Gates.subject_fate(m,
               subject_state: fn _ -> :none end,
               retired_graphs: fn -> {:ok, ["g"]} end
             )

    # Retirement is judged before the snapshot (review F-2 on PR
    # #431): a retired graph's subject can still carry a standing,
    # unlanded snapshot — the gate is dead either way.
    assert {:retired, "g/subject"} =
             Gates.subject_fate(m,
               subject_state: fn _ -> {:ok, "active"} end,
               retired_graphs: fn -> {:ok, ["g"]} end
             )

    assert :alive = Gates.subject_fate(m, subject_state: fn _ -> {:ok, "active"} end)

    assert :alive =
             Gates.subject_fate(m,
               subject_state: fn _ -> :none end,
               retired_graphs: fn -> {:ok, ["other"]} end
             )

    # An unreadable subject is an error, never a judgement of gone.
    assert {:error, _} = Gates.subject_fate(m, subject_state: fn _ -> {:error, :boom} end)
    refute Gates.subject_gone?(m, subject_state: fn _ -> {:error, :boom} end)

    # No subject: the gate is not about a node at all.
    assert :no_subject = Gates.subject_fate(gated_machine())
  end

  test "the re-surface id is deterministic per gate record and changes when the gate is re-asked" do
    m = gated_machine(%{"gateExpiresAt" => "2026-12-23T01:00:00.000Z"})
    id = Gates.resurface_id(m)
    assert is_binary(id)
    assert String.starts_with?(id, "gate-resurface-")
    assert Gates.resurface_id(m) == id

    # Answer and re-ask: a new GATE record at a new seq — a new id,
    # so the new gate's expiry re-surfaces on its own.
    {m, _} = send!(m, %{"type" => "GATE_APPROVE"})
    {m, _} = send!(m, %{"type" => "GATE", "question" => "again?"})
    assert Gates.resurface_id(m) != id
  end

  test "the re-surface id survives the persisted-snapshot round trip the sweep reads" do
    # The gate leg builds its machines from persisted snapshots
    # (review F-3 on PR #431): the snapshot carries the full history
    # in context, so the id derived there is the id derived live.
    m = gated_machine(%{"gateExpiresAt" => "2026-12-23T01:00:00.000Z"})

    snapshot =
      %{"value" => Machine.state(m), "context" => Machine.context(m)}
      |> Jason.encode!()
      |> Jason.decode!()

    rebuilt = Machine.from_persisted_snapshot(snapshot)
    assert Gates.resurface_id(rebuilt) == Gates.resurface_id(m)
  end

  # ----------------------------------------------------------------
  # The sweep leg, over seams

  defp sweep_opts(extra) do
    Keyword.merge(
      [
        nodes: fn _prefix -> {:ok, ["g/gate"]} end,
        read: fn _node_id -> {:ok, gated_machine()} end,
        transition: fn _node_id, event, _opts ->
          send(self(), {:drove, event})
          {:ok, %{"event" => event["type"], "to" => "held"}}
        end,
        seed_receipt: fn receipt_id, _tool, _outcome, _detail, _corr ->
          send(self(), {:seeded, receipt_id})
          :ok
        end,
        receipt: fn _receipt_id -> :none end,
        subject_state: fn _subject -> {:ok, "active"} end,
        retired_graphs: fn -> {:ok, []} end
      ],
      extra
    )
  end

  test "a gate whose subject landed is held with reason 'gate subject gone'" do
    m =
      gated_machine(%{
        "gateSubject" => "g/subject",
        "gateExpiresAt" => "2026-12-23T01:00:00.000Z"
      })

    opts =
      sweep_opts(
        read: fn _ -> {:ok, m} end,
        subject_state: fn _ -> {:ok, "landed"} end
      )

    assert {:ok, [{:subject_gone, "g/gate", _record}]} = Gates.sweep(opts)
    assert_received {:drove, event}
    assert event["type"] == "STOP"
    assert event["reason"] =~ "gate subject gone"
    assert event["reason"] =~ "g/subject"
    # The subject's death is judged before expiry: no re-surface.
    refute_received {:seeded, _}
  end

  test "an expired gate re-surfaces exactly once: the receipt is the mark" do
    m = gated_machine(%{"gateExpiresAt" => "2026-12-23T01:00:00.000Z"})
    {:ok, after_expiry, _} = DateTime.from_iso8601("2026-12-23T02:00:00.000Z")
    receipt_id = Gates.resurface_id(m)

    opts = sweep_opts(now: after_expiry, read: fn _ -> {:ok, m} end)
    assert {:ok, [{:resurfaced, "g/gate", ^receipt_id}]} = Gates.sweep(opts)
    assert_received {:seeded, ^receipt_id}
    refute_received {:drove, _}

    # The receipt now stands in the ledger: a later tick seeds nothing.
    opts =
      sweep_opts(
        now: after_expiry,
        read: fn _ -> {:ok, m} end,
        receipt: fn _ -> {:ok, %{"receipt_id" => receipt_id}} end
      )

    assert {:ok, []} = Gates.sweep(opts)
    refute_received {:seeded, _}
  end

  test "an unexpired, live-subject gate is left entirely alone" do
    m =
      gated_machine(%{
        "gateSubject" => "g/subject",
        "gateExpiresAt" => "2027-12-23T01:00:00.000Z"
      })

    {:ok, now, _} = DateTime.from_iso8601("2026-12-23T02:00:00.000Z")
    opts = sweep_opts(now: now, read: fn _ -> {:ok, m} end)

    assert {:ok, []} = Gates.sweep(opts)
    refute_received {:drove, _}
    refute_received {:seeded, _}
  end

  test "a non-gated node is skipped whatever its context carries" do
    {:ok, m, _} =
      Machine.new("g/gate", "t", "owner-1")
      |> Machine.send(%{"type" => "ACTIVATE", "at" => @at})

    opts = sweep_opts(read: fn _ -> {:ok, m} end)
    assert {:ok, []} = Gates.sweep(opts)
  end
end
