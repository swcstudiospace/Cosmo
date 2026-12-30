defmodule CosmoHost.Continuum.AttemptsTest do
  # async: false — one test enables the ledger against the Databend
  # stand-in, which rewrites the Ledger app env for its duration.
  use ExUnit.Case, async: false

  alias CosmoHost.Continuum.{Attempts, Driver, Machine, Node}
  alias CosmoHost.TestDatabend
  alias CosmoHost.Continuum.Ledger

  @moduletag :tmp_dir

  # The budget's counting seams stand in for the ledger (disabled in
  # the test env); one test below exercises the real ledger path
  # against the Databend stand-in.

  defp unique_id(tag), do: "test-attempts/#{tag}-#{System.unique_integer([:positive])}"

  # An Agent holding %{ {node_id, fingerprint} => count }, with the
  # record seam standing in for the ledger's one-row-per-call
  # receipts (the count is the rows under the fingerprint).
  defp counter_seams do
    {:ok, agent} = Agent.start_link(fn -> %{} end)

    count = fn node_id, fp ->
      {:ok, Agent.get(agent, &Map.get(&1, {node_id, fp}, 0))}
    end

    record = fn node_id, _step, fp, _error, n ->
      Agent.update(agent, &Map.put(&1, {node_id, fp}, n))
      :ok
    end

    [count: count, record: record]
  end

  defp machine_in(state, node_id \\ "g/n") do
    machine = Machine.new(node_id, "t", "owner")

    case state do
      "proposed" ->
        machine

      "active" ->
        {:ok, machine, _} = Machine.send(machine, %{"type" => "ACTIVATE"})
        machine

      "held" ->
        {:ok, machine, _} = Machine.send(machine, %{"type" => "ACTIVATE"})
        {:ok, machine, _} = Machine.send(machine, %{"type" => "HOLD", "reason" => "a hold"})
        machine

      "landed" ->
        {:ok, machine, _} = Machine.send(machine, %{"type" => "ACTIVATE"})

        {:ok, machine, _} =
          Machine.send(machine, %{"type" => "LAND", "evidenceRef" => "ledger://receipts/x"})

        machine
    end
  end

  defp read_of(machine), do: fn _node_id -> {:ok, machine} end

  # ----------------------------------------------------------------
  # Fingerprinting

  test "the fingerprint keys on step + error, never step alone" do
    fp = Attempts.fingerprint("deploy", "boom")

    assert fp == Attempts.fingerprint("deploy", "boom")
    assert fp != Attempts.fingerprint("deploy", "a different failure")
    assert fp != Attempts.fingerprint("rollback", "boom")
    assert fp != Attempts.fingerprint("deploy", "")
  end

  test "the fingerprint normalises case and whitespace, matching the Muse-side core (W4)" do
    # The W4 construction (agent-tasks-sync/continuum.py):
    # sha256(step <> <<0>> <> whitespace-collapsed-downcased error),
    # first 16 hex chars. This vector is that construction's output
    # for ("deploy", "Boom  Failure") — the layers agree.
    assert Attempts.fingerprint("deploy", "Boom  Failure") == "3b69e791bba01d61"
    assert Attempts.fingerprint("deploy", "boom failure") == "3b69e791bba01d61"
  end

  # ----------------------------------------------------------------
  # Recording + budget

  test "attempts count per fingerprint; a different error starts its own count" do
    id = unique_id("count")
    seams = counter_seams()
    opts = seams ++ [read: read_of(machine_in("active", id)), budget: 25]

    assert {:ok, 1, fp} = Attempts.record(id, "deploy", "boom", opts)
    assert {:ok, 2, ^fp} = Attempts.record(id, "deploy", "boom", opts)
    assert {:ok, 1, other} = Attempts.record(id, "deploy", "a different failure", opts)
    assert other != fp
    assert {:ok, 2} = Attempts.count(id, "deploy", "boom", opts)
  end

  test "identical fingerprint at budget forces a HOLD with the fingerprint as the reason" do
    id = unique_id("budget")
    seams = counter_seams()
    test = self()

    transition = fn node_id, event, _opts ->
      send(test, {:forced, node_id, event})
      {:ok, %{"event" => event["type"]}}
    end

    opts =
      seams ++
        [read: read_of(machine_in("active", id)), budget: 3, transition: transition]

    assert {:ok, 1, fp} = Attempts.record(id, "deploy", "boom", opts)
    assert {:ok, 2, ^fp} = Attempts.record(id, "deploy", "boom", opts)

    assert {:budget_exhausted, ^fp, 3, {:ok, _}} =
             Attempts.record(id, "deploy", "boom", opts)

    assert_received {:forced, ^id, %{"type" => "HOLD", "reason" => reason}}
    assert reason =~ fp
    assert reason =~ "attempt budget exhausted"
    assert reason =~ "REPROPOSE"
  end

  test "from proposed the budget close is STOP (HOLD is not a legal step there)" do
    id = unique_id("proposed")
    seams = counter_seams()
    test = self()

    transition = fn _node_id, event, _opts ->
      send(test, {:forced, event})
      {:ok, %{"event" => event["type"]}}
    end

    opts =
      seams ++
        [read: read_of(machine_in("proposed", id)), budget: 1, transition: transition]

    assert {:budget_exhausted, _fp, 1, {:ok, _}} = Attempts.record(id, "deploy", "boom", opts)
    assert_received {:forced, %{"type" => "STOP"}}
  end

  test "recording against a held or landed node is skipped — nothing is written or incremented" do
    seams = counter_seams()
    test = self()

    record_spy = fn node_id, step, fp, error, n ->
      send(test, :recorded)
      seams[:record].(node_id, step, fp, error, n)
    end

    for state <- ["held", "landed"] do
      id = unique_id(state)
      opts = [count: seams[:count], record: record_spy, read: read_of(machine_in(state, id))]

      assert {:skipped, ^state} = Attempts.record(id, "deploy", "boom", opts)
      assert {:ok, 0} = Attempts.count(id, "deploy", "boom", opts)
    end

    refute_received :recorded
  end

  # ----------------------------------------------------------------
  # run/4 — the step-executor surface

  test "run passes results through and records only failures" do
    id = unique_id("run")
    seams = counter_seams()
    opts = seams ++ [read: read_of(machine_in("active", id)), budget: 25]

    assert {:ok, :done} = Attempts.run(id, "deploy", fn -> {:ok, :done} end, opts)
    assert {:error, "boom"} = Attempts.run(id, "deploy", fn -> {:error, "boom"} end, opts)
    assert {:ok, 1} = Attempts.count(id, "deploy", "boom", opts)
  end

  test "run at budget reports budget_exhausted, and a held node is never even run against" do
    id = unique_id("run-budget")
    seams = counter_seams()
    transition = fn _node_id, event, _opts -> {:ok, %{"event" => event["type"]}} end

    opts =
      seams ++
        [read: read_of(machine_in("active", id)), budget: 2, transition: transition]

    assert {:error, "boom"} = Attempts.run(id, "deploy", fn -> {:error, "boom"} end, opts)

    assert {:budget_exhausted, _fp, 2, {:ok, _}} =
             Attempts.run(id, "deploy", fn -> {:error, "boom"} end, opts)

    held_opts = [read: read_of(machine_in("held", id))]
    test = self()

    assert {:skipped, "held"} =
             Attempts.run(
               id,
               "deploy",
               fn ->
                 send(test, :ran)
                 {:error, "boom"}
               end,
               held_opts
             )

    refute_received :ran
  end

  # ----------------------------------------------------------------
  # The budget hold's return path (Driver level)

  defp mirror do
    %{
      insert: fn _node, _graph, _seq, _record, _ref -> :ok end,
      publish: fn _node, seq, _record -> {:ok, seq} end,
      snapshot: fn _node, _graph, _machine -> :ok end
    }
  end

  test "a budget hold refuses RESUME through the Driver; REPROPOSE is the way back" do
    id = unique_id("driver")
    fp = Attempts.fingerprint("deploy", "boom")
    reason = Attempts.budget_reason("deploy", fp, 25)

    assert {:ok, _} = Driver.transition(id, %{"type" => "ACTIVATE"}, mirror: mirror())

    assert {:ok, _} =
             Driver.transition(id, %{"type" => "HOLD", "reason" => reason}, mirror: mirror())

    assert {:refused, why} = Driver.transition(id, %{"type" => "RESUME"}, mirror: mirror())
    assert why =~ "attempt budget"
    assert why =~ "REPROPOSE"

    assert {:ok, record} = Driver.transition(id, %{"type" => "REPROPOSE"}, mirror: mirror())
    assert record["to"] == "proposed"
  end

  test "the forced hold is driven with attempts: false — its own mirror failure cannot recurse" do
    id = unique_id("norecurse")
    seams = counter_seams()
    test = self()

    transition = fn _node_id, _event, opts ->
      send(test, {:hold_opts, Keyword.get(opts, :attempts)})
      {:error, {:mirror_failed, "HOLD", :down}}
    end

    opts = seams ++ [read: read_of(machine_in("active", id)), budget: 1, transition: transition]

    # The hold fails; the result is returned, not re-entered —
    # with the seam honouring `attempts: false` the way the Driver
    # does, no second forced hold is attempted (review F-1/F-8).
    assert {:budget_exhausted, _fp, 1, {:error, {:mirror_failed, "HOLD", :down}}} =
             Attempts.record(id, "deploy", "boom", opts)

    assert_received {:hold_opts, false}
    refute_received {:hold_opts, _}
  end

  test "a budget hold refuses RESUME on the unmirrored path too; REPROPOSE is the way back" do
    id = unique_id("send-event")
    fp = Attempts.fingerprint("deploy", "boom")
    reason = Attempts.budget_reason("deploy", fp, 25)

    assert {:ok, _} = Driver.transition(id, %{"type" => "ACTIVATE"}, mirror: mirror())

    assert {:ok, _} =
             Driver.transition(id, %{"type" => "HOLD", "reason" => reason}, mirror: mirror())

    # Node.send_event never reaches the Driver — its own guard
    # carries the budget rule (review F-7).
    assert {:refused, "held"} = Node.send_event(id, %{"type" => "RESUME"})
    assert {:ok, record} = Node.send_event(id, %{"type" => "REPROPOSE"})
    assert record["to"] == "proposed"
  end

  test "an ordinary hold still RESUMEs — the budget guard does not overreach" do
    id = unique_id("ordinary")

    assert {:ok, _} = Driver.transition(id, %{"type" => "ACTIVATE"}, mirror: mirror())

    assert {:ok, _} =
             Driver.transition(id, %{"type" => "HOLD", "reason" => "operator hold"},
               mirror: mirror()
             )

    assert {:ok, record} = Driver.transition(id, %{"type" => "RESUME"}, mirror: mirror())
    assert record["to"] == "active"
  end

  test "budget_hold? recognises only a budget reason on a held node" do
    id = unique_id("recognise")
    assert Attempts.budget_hold?(machine_in("held", id)) == false

    machine = Machine.new(id, "t", "owner")
    {:ok, machine, _} = Machine.send(machine, %{"type" => "ACTIVATE"})

    {:ok, machine, _} =
      Machine.send(machine, %{
        "type" => "HOLD",
        "reason" => Attempts.budget_reason("deploy", "abc123", 25)
      })

    assert Attempts.budget_hold?(machine)
  end

  # ----------------------------------------------------------------
  # The real ledger path (Databend stand-in)

  test "attempt receipts count through the ledger, one row per record call", %{tmp_dir: tmp} do
    {:ok, store} = Agent.start_link(fn -> MapSet.new() end)
    test = self()

    TestDatabend.start!(tmp, fn
      "REPLACE INTO continuum_receipts" <> sql ->
        [_, id] = Regex.run(~r/VALUES \('([^']+)'/, sql)
        Agent.update(store, &MapSet.put(&1, id))
        send(test, {:receipt, id})
        []

      "SELECT count() FROM continuum_receipts" <> sql ->
        [_, prefix] = Regex.run(~r/LIKE '([^']+)%'/, sql)
        n = Agent.get(store, fn ids -> Enum.count(ids, &String.starts_with?(&1, prefix)) end)
        [[n]]

      sql ->
        send(test, {:unexpected_sql, sql})
        []
    end)

    id = unique_id("ledger")
    fp = Attempts.fingerprint("deploy", "boom")

    assert {:ok, 0} = Ledger.count_attempts(id, fp)
    assert :ok = Ledger.record_attempt(id, "deploy", fp, "boom", 1)
    assert :ok = Ledger.record_attempt(id, "deploy", fp, "boom", 2)
    # A third record call — even one whose recorder observed the
    # same count as the second (two drains racing) — is a third
    # row: receipt ids carry a unique suffix per call, so
    # concurrent attempts can never collapse into one row and slip
    # the budget (review F-4).
    assert :ok = Ledger.record_attempt(id, "deploy", fp, "boom", 2)
    assert {:ok, 3} = Ledger.count_attempts(id, fp)

    # A different fingerprint on the same node counts separately.
    other = Attempts.fingerprint("deploy", "a different failure")
    assert :ok = Ledger.record_attempt(id, "deploy", other, "a different failure", 1)
    assert {:ok, 1} = Ledger.count_attempts(id, other)
    assert {:ok, 3} = Ledger.count_attempts(id, fp)

    refute_received {:unexpected_sql, _}
  end

  # ----------------------------------------------------------------
  # Integration pins for the round-1/round-2 review findings

  test "a persistently failing mirror cannot recurse the budget (F-1/F-8, integration)",
       %{tmp_dir: tmp} do
    # The ledger gate is enabled (stand-in) so the Driver records
    # attempts; the counting itself runs on the Agent seams. Every
    # statement the real mirror makes against the stand-in is
    # answered with empty rows — success or failure there does not
    # matter to this test: what matters is that every call RETURNS.
    TestDatabend.start!(tmp, fn _sql -> [] end)

    failing_mirror = %{
      insert: fn _node, _graph, _seq, _record, _ref -> {:error, :down} end,
      publish: fn _node, seq, _record -> {:ok, seq} end,
      snapshot: fn _node, _graph, _machine -> :ok end
    }

    seams = counter_seams()
    id = unique_id("recursion")

    assert {:ok, _} =
             Driver.transition(id, %{"type" => "ACTIVATE", "holder" => "recursion-test"},
               mirror: mirror()
             )

    opts = [mirror: failing_mirror, budget: 3] ++ seams
    heartbeat = %{"type" => "HEARTBEAT", "holder" => "recursion-test"}

    for _ <- 1..3 do
      assert {:error, {:mirror_failed, "HEARTBEAT", :down}} =
               Driver.transition(id, heartbeat, opts)
    end

    # The third failure reached the budget and forced a HOLD
    # through the real mirror; with `attempts: false` on that
    # close, its own outcome — whatever the stand-in made of it —
    # was returned, not re-recorded. The counter stands at exactly
    # the three recorded attempts, and a fourth call still returns
    # instead of dying in recursion.
    assert {:ok, 3} = Attempts.count(id, "transition:HEARTBEAT", ":down", seams)
    assert is_tuple(Driver.transition(id, heartbeat, opts))
    assert {:ok, 3} = Attempts.count(id, "transition:HEARTBEAT", ":down", seams)
  end

  test "send_event LAND applies the ledger evidence guard on the unmirrored path (F-15)",
       %{tmp_dir: tmp} do
    TestDatabend.start!(tmp, fn
      "SELECT receipt_id FROM continuum_receipts WHERE receipt_id = 'w2-good'" <> _ ->
        [["w2-good"]]

      _sql ->
        []
    end)

    id = unique_id("send-event-land")
    assert {:ok, _} = Driver.transition(id, %{"type" => "ACTIVATE"}, mirror: mirror())

    # No ref at all, and a ref that does not resolve: both refused,
    # node unchanged (the nil case pins the lookup's catch-all —
    # review F-2/F-17 — as behaviour, not just code reading).
    assert {:refused, "active"} = Node.send_event(id, %{"type" => "LAND"})

    assert {:refused, "active"} =
             Node.send_event(id, %{"type" => "LAND", "evidenceRef" => "ledger://receipts/nope"})

    assert {:ok, record} =
             Node.send_event(id, %{"type" => "LAND", "evidenceRef" => "ledger://receipts/w2-good"})

    assert record["to"] == "landed"
  end
end
