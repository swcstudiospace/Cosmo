defmodule CosmoHost.Agent.Tools.Superpose.CycleTest do
  @moduledoc """
  L-17: the kernel deliberation cycle, driven from the judge's
  readings. These tests call the real NIF (loaded in the test
  env, as kernel_test.exs establishes) with hand-built decisions
  — the cycle's agreement/divergence verdicts are the unit's
  substance.
  """
  use ExUnit.Case, async: true

  alias CosmoHost.Agent.Tools.Superpose.Cycle

  defp cand(n), do: %{n: n, lens: "lens#{n}", result: {:ok, "answer #{n}"}}

  defp score(truth, opts \\ []) do
    %{
      truth: truth,
      beauty: Keyword.get(opts, :beauty, 90),
      power: Keyword.get(opts, :power, 90),
      veto: truth < 92 or Keyword.get(opts, :veto, false),
      power_veto: Keyword.get(opts, :power_veto, false),
      beauty_veto: false,
      reason: "r"
    }
  end

  test "sole-above-floor winner: the cycle runs to archive and agrees" do
    answered = [cand(1), cand(2), cand(3)]
    scores = %{1 => score(95), 2 => score(50), 3 => score(40)}

    trace = Cycle.trace({:winner, cand(1), :sole_above_floor}, answered, scores)

    assert trace.chosen == 1
    assert trace.agreement == "agrees"
    assert trace.divergence == nil
    assert hd(trace.stages) == "observe"
    assert "collapsed" in trace.stages
    assert List.last(trace.stages) == "archived"
  end

  test "explicit choice of a below-floor branch: kernel refuses, divergence named (SOUL condition 1 seam)" do
    answered = [cand(1), cand(2), cand(3)]
    scores = %{1 => score(95), 2 => score(50), 3 => score(40)}

    trace = Cycle.trace({:winner, cand(2), :explicit_choice}, answered, scores)

    assert trace.agreement == "diverges"
    assert trace.divergence =~ "candidate 2"
    assert trace.chosen == nil
  end

  test "explicit choice of an above-floor branch: kernel takes it and agrees" do
    answered = [cand(1), cand(2), cand(3)]
    scores = %{1 => score(95), 2 => score(50), 3 => score(40)}

    trace = Cycle.trace({:winner, cand(1), :explicit_choice}, answered, scores)

    assert trace.chosen == 1
    assert trace.agreement == "agrees"
    assert List.last(trace.stages) == "archived"
  end

  test "a Power-vetoed branch cannot be chosen kernel-side either" do
    answered = [cand(1), cand(2), cand(3)]
    scores = %{1 => score(99, power_veto: true), 2 => score(95), 3 => score(40)}

    trace = Cycle.trace({:winner, cand(1), :explicit_choice}, answered, scores)

    assert trace.agreement == "diverges"
    assert trace.chosen == nil
  end

  test "all vetoed: the kernel deadlocks and agrees" do
    answered = [cand(1), cand(2), cand(3)]
    scores = %{1 => score(0), 2 => score(10), 3 => score(20)}

    trace = Cycle.trace({:all_vetoed, false}, answered, scores)

    assert trace.deadlocked
    assert trace.agreement == "agrees"
    assert trace.chosen == nil
  end

  test "no-collapse outcome: the kernel is driven through scoring only, never asked to collapse" do
    answered = [cand(1), cand(2), cand(3)]
    scores = %{1 => score(95), 2 => score(96), 3 => score(40)}

    trace = Cycle.trace({:no_collapse, {:several_above, 2}, answered}, answered, scores)

    assert trace.agreement == "not_applicable"
    assert trace.chosen == nil
    refute "collapsed" in trace.stages
  end

  test "an unscored answered branch is named in the trace" do
    answered = [cand(1), cand(2), cand(3)]
    scores = %{1 => score(95), 3 => score(40)}

    trace = Cycle.trace({:winner, cand(1), :sole_above_floor}, answered, scores)

    assert trace.unscored == [2]
    assert trace.chosen == 1
  end

  test "sole winner with low Beauty+Power: the kernel's surge standing bar names a divergence" do
    answered = [cand(1), cand(2), cand(3)]
    scores = %{1 => score(95, beauty: 80, power: 80), 2 => score(50), 3 => score(40)}

    trace = Cycle.trace({:winner, cand(1), :sole_above_floor}, answered, scores)

    assert trace.agreement == "diverges"
    assert trace.divergence =~ "surge refused"
    assert trace.chosen == nil
  end

  test "fewer than 3 answered branches: the kernel refuses the open and the trace says so" do
    answered = [cand(1), cand(2)]
    scores = %{1 => score(95), 2 => score(50)}

    trace = Cycle.trace({:winner, cand(1), :sole_above_floor}, answered, scores)

    assert trace.opened == false
    assert trace.agreement == "not_applicable"
    assert trace.chosen == nil
    assert Cycle.line(trace) =~ "not opened"
  end

  test "line/1 renders the stage path, the choice and the agreement" do
    answered = [cand(1), cand(2), cand(3)]
    scores = %{1 => score(95), 2 => score(50), 3 => score(40)}
    trace = Cycle.trace({:winner, cand(1), :sole_above_floor}, answered, scores)

    line = Cycle.line(trace)
    assert line =~ "kernel cycle:"
    assert line =~ "chose candidate 1"
    assert line =~ "agreement: agrees"
    assert Cycle.line(nil) == ""
  end
end
