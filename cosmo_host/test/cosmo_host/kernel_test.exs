defmodule CosmoHost.KernelTest do
  use ExUnit.Case, async: true

  alias CosmoHost.Native

  defp step!(cycle, event) do
    {true, cycle, _stage, _chosen, _deadlocked} = Native.cycle_step(cycle, event)
    cycle
  end

  defp score(branch, truth) do
    {:score, %{branch: branch, truth: truth, beauty: 1000, power: 1000, power_veto: false}}
  end

  test "the kernel twin is loaded" do
    assert Native.kernel_version() =~ ~r/^\d+\.\d+\.\d+$/
  end

  test "phase steps accept legal events and leave refused ones unchanged" do
    assert Native.phase_step("proposed", "ACTIVATE", "none", false) ==
             {:ok, {true, "active", "none"}}

    assert Native.phase_step("active", "LAND", "none", false) ==
             {:ok, {false, "active", "none"}}

    assert Native.phase_step("active", "LAND", "none", true) ==
             {:ok, {true, "landed", "none"}}

    assert Native.phase_step("held", "RESUME", "gated", false) ==
             {:ok, {true, "gated", "none"}}

    assert Native.phase_step("landed", "ACTIVATE", "none", true) ==
             {:ok, {false, "landed", "none"}}
  end

  test "unknown names are errors and wrong types raise without harming the VM" do
    assert Native.phase_step("x", "ACTIVATE", "none", false) == {:error, :unknown_state}
    assert Native.phase_step("active", "x", "none", false) == {:error, :unknown_event}
    assert Native.phase_step("active", "GATE", "x", false) == {:error, :unknown_origin}
    assert_raise ArgumentError, fn -> Native.phase_step(:active, "GATE", "none", false) end
    assert_raise ArgumentError, fn -> Native.phase_step(<<255>>, "GATE", "none", false) end
    assert_raise ArgumentError, fn -> Native.cycle_step(make_ref(), :emit) end
    assert_raise ArgumentError, fn -> Native.cycle_step(Native.cycle_new(), {:open, -1}) end
  end

  test "a cycle collapses to a live branch, then emits and archives" do
    cycle =
      Native.cycle_new()
      |> step!({:open, %{branches: 3}})
      |> step!(score(0, 919))
      |> step!(score(1, 1000))

    assert {false, _, "reflect", nil, false} =
             Native.cycle_step(cycle, {:collapse_choice, %{branch: 0}})

    assert {true, collapsed, "collapsed", 1, false} = Native.cycle_step(cycle, :collapse_surge)

    # A step never changes the cycle it was given.
    assert {false, _, "reflect", nil, false} = Native.cycle_step(cycle, :emit)

    assert {true, _, "archived", 1, false} =
             collapsed |> step!(:emit) |> Native.cycle_step(:archive)
  end

  test "a cycle with every branch vetoed is deadlocked" do
    cycle =
      Native.cycle_new()
      |> step!({:open, %{branches: 3}})
      |> step!(score(0, 0))
      |> step!(score(1, 0))

    assert {true, deadlocked, "reflect", nil, true} = Native.cycle_step(cycle, score(2, 0))

    assert {true, _, "reflect", nil, false} =
             Native.cycle_step(deadlocked, {:open, %{branches: 3}})
  end
end
