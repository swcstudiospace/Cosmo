defmodule CosmoHost.Agent.GoalDriverTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Agent.GoalDriver
  alias CosmoHost.Agent.Journal

  describe "the transition table" do
    test "the lawful path: propose, activate, gate, approve, land" do
      assert {:ok, state} = GoalDriver.transition(nil, "propose")
      assert state["phase"] == "proposed"

      assert {:ok, state} = GoalDriver.transition(state, "activate")
      assert state["phase"] == "active"

      assert {:ok, state} = GoalDriver.transition(state, "gate")
      assert state["phase"] == "gated"

      assert {:ok, state} = GoalDriver.transition(state, "gate_approve")
      assert state["phase"] == "active"

      assert {:ok, state} =
               GoalDriver.transition(state, "land", %{"evidence" => "verdict at turn 3"})

      assert state["phase"] == "landed"
    end

    test "land without evidence is refused, and landed is terminal" do
      {:ok, state} = GoalDriver.transition(nil, "propose")
      {:ok, state} = GoalDriver.transition(state, "activate")

      assert :refused = GoalDriver.transition(state, "land")
      assert :refused = GoalDriver.transition(state, "land", %{"evidence" => ""})

      {:ok, landed} = GoalDriver.transition(state, "land", %{"evidence" => "receipt 1"})
      assert :refused = GoalDriver.transition(landed, "activate")
      assert :refused = GoalDriver.transition(landed, "hold")
    end

    test "hold remembers where it was held from; resume returns there" do
      {:ok, state} = GoalDriver.transition(nil, "propose")
      {:ok, state} = GoalDriver.transition(state, "activate")
      {:ok, state} = GoalDriver.transition(state, "gate")
      {:ok, held} = GoalDriver.transition(state, "hold")
      assert held["held_from"] == "gated"

      assert {:ok, resumed} = GoalDriver.transition(held, "resume")
      assert resumed["phase"] == "gated"

      {:ok, held} = GoalDriver.transition(resumed, "gate_reject")
      assert {:ok, proposed} = GoalDriver.transition(held, "repropose")
      assert proposed["phase"] == "proposed"
    end

    test "everything else is refused" do
      assert :refused = GoalDriver.transition(nil, "activate")
      assert :refused = GoalDriver.transition(nil, "land", %{"evidence" => "x"})

      {:ok, state} = GoalDriver.transition(nil, "propose")
      assert :refused = GoalDriver.transition(state, "gate")
      assert :refused = GoalDriver.transition(state, "resume")
    end
  end

  describe "derivation from journal records" do
    test "phase_of folds the latest epoch and skips refused transitions" do
      records = [
        %{"kind" => "goal_phase", "epoch" => "e1", "event" => "propose"},
        %{"kind" => "goal_phase", "epoch" => "e1", "event" => "activate"},
        # A foreign record the table refuses cannot move the node.
        %{"kind" => "goal_phase", "epoch" => "e1", "event" => "gate_approve"},
        %{"kind" => "goal_phase", "epoch" => "e1", "event" => "gate"},
        %{"kind" => "input", "epoch" => "e1"},
        %{"kind" => "goal_phase", "epoch" => "e2", "event" => "propose"},
        %{"kind" => "goal_phase", "epoch" => "e2", "event" => "activate"}
      ]

      assert %{"phase" => "active", "epoch" => "e2"} = GoalDriver.phase_of(records)
      assert GoalDriver.phase_of([]) == nil
    end

    test "a foreign record of a newer epoch does not reset the standing node" do
      records = [
        %{"kind" => "goal_phase", "epoch" => "e1", "event" => "propose"},
        %{"kind" => "goal_phase", "epoch" => "e1", "event" => "activate"},
        # Stale/foreign: a new epoch's non-propose record is skipped,
        # not a fold reset that would lose the standing node.
        %{"kind" => "goal_phase", "epoch" => "e2", "event" => "activate"},
        %{"kind" => "goal_phase", "epoch" => "e1", "event" => "gate"}
      ]

      assert %{"phase" => "gated", "epoch" => "e1"} = GoalDriver.phase_of(records)
    end
  end

  describe "recording in the journal" do
    setup do
      %{session: "agt-goal-#{System.unique_integer([:positive])}"}
    end

    test "bound proposes and activates; the phase is read back from the journal",
         %{session: session} do
      assert {:error, :no_goal} = GoalDriver.phase(session, Journal.Memory)

      assert :ok = GoalDriver.bound(session, "epoch-1", Journal.Memory)

      assert {:ok, %{"phase" => "active", "epoch" => "epoch-1"}} =
               GoalDriver.phase(session, Journal.Memory)

      # Binding again under the same epoch appends nothing.
      assert :ok = GoalDriver.bound(session, "epoch-1", Journal.Memory)
      assert {:ok, history} = GoalDriver.history(session, Journal.Memory)
      assert Enum.map(history, & &1["event"]) == ["propose", "activate"]
    end

    test "gate, hold, resume and land walk the node through its phases", %{session: session} do
      :ok = GoalDriver.bound(session, "epoch-1", Journal.Memory)

      assert {:ok, _} =
               GoalDriver.record(
                 session,
                 "gate",
                 [epoch: "epoch-1", reason: "needs a key"],
                 Journal.Memory
               )

      assert {:ok, %{"phase" => "gated"}} = GoalDriver.phase(session, Journal.Memory)

      assert {:ok, _} =
               GoalDriver.record(
                 session,
                 "hold",
                 [epoch: "epoch-1", reason: "operator away"],
                 Journal.Memory
               )

      assert {:ok, %{"phase" => "held", "held_from" => "gated"}} =
               GoalDriver.phase(session, Journal.Memory)

      assert {:ok, _} = GoalDriver.record(session, "resume", [epoch: "epoch-1"], Journal.Memory)
      assert {:ok, %{"phase" => "gated"}} = GoalDriver.phase(session, Journal.Memory)

      # The gate stands until the operator answers it elsewhere: the
      # driver cannot approve its own gate, and a gated node cannot
      # land.
      assert {:error, :gate_answers_are_the_operators} =
               GoalDriver.record(session, "gate_approve", [epoch: "epoch-1"], Journal.Memory)

      assert {:error, :refused} =
               GoalDriver.record(
                 session,
                 "land",
                 [epoch: "epoch-1", evidence: "verdict at turn 4"],
                 Journal.Memory
               )

      assert {:ok, %{"phase" => "gated"}} = GoalDriver.phase(session, Journal.Memory)
    end

    test "land from active carries its evidence and is terminal", %{session: session} do
      :ok = GoalDriver.bound(session, "epoch-1", Journal.Memory)

      assert {:ok, _} =
               GoalDriver.record(
                 session,
                 "land",
                 [epoch: "epoch-1", evidence: "verdict at turn 4"],
                 Journal.Memory
               )

      assert {:ok, %{"phase" => "landed"}} = GoalDriver.phase(session, Journal.Memory)

      assert {:error, :refused} =
               GoalDriver.record(session, "hold", [epoch: "epoch-1"], Journal.Memory)
    end

    test "gate answers are the operator's: record refuses them", %{session: session} do
      :ok = GoalDriver.bound(session, "epoch-1", Journal.Memory)

      assert {:ok, _} =
               GoalDriver.record(
                 session,
                 "gate",
                 [epoch: "epoch-1", reason: "needs a key"],
                 Journal.Memory
               )

      assert {:error, :gate_answers_are_the_operators} =
               GoalDriver.record(session, "gate_approve", [epoch: "epoch-1"], Journal.Memory)

      assert {:error, :gate_answers_are_the_operators} =
               GoalDriver.record(session, "gate_reject", [epoch: "epoch-1"], Journal.Memory)

      assert {:ok, %{"phase" => "gated"}} = GoalDriver.phase(session, Journal.Memory)

      assert {:ok, history} = GoalDriver.history(session, Journal.Memory)
      refute Enum.any?(history, &(&1["event"] in ["gate_approve", "gate_reject"]))
    end

    test "a refused transition appends nothing", %{session: session} do
      :ok = GoalDriver.bound(session, "epoch-1", Journal.Memory)

      assert {:error, :refused} =
               GoalDriver.record(session, "land", [epoch: "epoch-1"], Journal.Memory)

      assert {:ok, history} = GoalDriver.history(session, Journal.Memory)
      assert Enum.map(history, & &1["event"]) == ["propose", "activate"]
    end

    test "a stale epoch cannot move another epoch's node", %{session: session} do
      :ok = GoalDriver.bound(session, "epoch-1", Journal.Memory)

      assert {:error, :stale_epoch} =
               GoalDriver.record(session, "hold", [epoch: "epoch-0"], Journal.Memory)

      assert {:ok, %{"phase" => "active", "epoch" => "epoch-1"}} =
               GoalDriver.phase(session, Journal.Memory)
    end

    test "a new epoch rebinds a landed node as a new incarnation", %{session: session} do
      :ok = GoalDriver.bound(session, "epoch-1", Journal.Memory)

      {:ok, _} =
        GoalDriver.record(session, "land", [epoch: "epoch-1", evidence: "done"], Journal.Memory)

      assert :ok = GoalDriver.bound(session, "epoch-2", Journal.Memory)

      assert {:ok, %{"phase" => "active", "epoch" => "epoch-2"}} =
               GoalDriver.phase(session, Journal.Memory)

      # The first incarnation's history stays in the journal.
      assert {:ok, history} = GoalDriver.history(session, Journal.Memory)
      assert Enum.count(history, &(&1["event"] == "land")) == 1
    end
  end
end
