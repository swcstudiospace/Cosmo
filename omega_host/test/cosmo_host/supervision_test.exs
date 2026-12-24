defmodule CosmoHost.SupervisionTest do
  @moduledoc """
  Supervision proof (ADR-001 §1): kill the load worker while callers are
  hammering it; the supervisor raises it (new pid) and service continues.

  Calls issued inside the restart window itself may fail — that is
  expected OTP behaviour (the name is briefly unregistered) and is NOT
  what this test asserts. The claim under test is: new pid, and calls
  succeed again after the restart.
  """
  use ExUnit.Case, async: false

  alias CosmoHost.LoadWorker

  defp hammer(callers, calls_each) do
    1..callers
    |> Enum.map(fn _ ->
      Task.async(fn ->
        Enum.count(1..calls_each, fn _ ->
          try do
            LoadWorker.ticks()
            true
          catch
            :exit, _ -> false
          end
        end)
      end)
    end)
    |> Enum.map(&Task.await/1)
    |> Enum.sum()
  end

  test "supervisor restarts the load worker after a kill, service continues" do
    pid1 = Process.whereis(LoadWorker)
    assert is_pid(pid1)
    assert is_integer(LoadWorker.ticks())

    # Load in flight at the moment of the kill.
    in_flight =
      Task.async(fn -> hammer(25, 40) end)

    Process.exit(pid1, :kill)
    _kill_window_successes = Task.await(in_flight)

    pid2 = wait_for_new_pid(pid1, 5_000)
    assert is_pid(pid2)
    assert pid2 != pid1

    # Service continuity: after the restart, a full hammer succeeds.
    assert hammer(10, 20) == 200

    # And the raised worker's own tick loop is running again.
    Process.sleep(60)
    assert LoadWorker.ticks() > 0
  end

  defp wait_for_new_pid(old_pid, timeout_ms) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms
    do_wait(old_pid, deadline)
  end

  defp do_wait(old_pid, deadline) do
    case Process.whereis(LoadWorker) do
      pid when is_pid(pid) and pid != old_pid ->
        pid

      _ ->
        if System.monotonic_time(:millisecond) > deadline do
          raise "LoadWorker was not restarted by its supervisor in time"
        end

        Process.sleep(10)
        do_wait(old_pid, deadline)
    end
  end
end
