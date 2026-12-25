defmodule CosmoHost.SupervisionTest do
  @moduledoc """
  Supervision proof (ADR-001 §1): kill the load worker while callers are
  hammering it; the application supervisor raises it (new pid) and service
  continues. Also: a continuum crash loop stays inside the continuum.

  Calls issued inside the restart window itself may fail — that is
  expected OTP behaviour (the name is briefly unregistered) and is NOT
  what this test asserts. The claim under test is: new pid, and calls
  succeed again after the restart.
  """
  use ExUnit.Case, async: false

  alias CosmoHost.LoadWorker

  @moduletag :capture_log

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
    {:ok, pid1} = Supervisor.start_child(CosmoHost.Supervisor, LoadWorker)

    on_exit(fn ->
      :ok = Supervisor.terminate_child(CosmoHost.Supervisor, LoadWorker)
      :ok = Supervisor.delete_child(CosmoHost.Supervisor, LoadWorker)
    end)

    assert is_integer(LoadWorker.ticks())

    # Load in flight at the moment of the kill.
    in_flight = Task.async(fn -> hammer(25, 40) end)

    Process.exit(pid1, :kill)
    _kill_window_successes = Task.await(in_flight)

    pid2 = wait_for_new_pid(LoadWorker, pid1)
    assert pid2 != pid1

    # Service continuity: after the restart, a full hammer succeeds.
    assert hammer(10, 20) == 200

    # And the raised worker's own tick loop is running again.
    Process.sleep(60)
    assert LoadWorker.ticks() > 0
  end

  test "a continuum crash loop does not take down the endpoint" do
    app = Process.whereis(CosmoHost.Supervisor)
    endpoint = Process.whereis(CosmoHostWeb.Endpoint)
    tree = Process.whereis(CosmoHost.Continuum.Supervisor)
    ref = Process.monitor(tree)

    crash_until_down(ref, 500)

    assert Process.whereis(CosmoHost.Supervisor) == app
    assert Process.whereis(CosmoHostWeb.Endpoint) == endpoint

    # The continuum comes back after its backoff; a supervisor registers before its children start.
    assert is_pid(wait_for_new_pid(CosmoHost.Continuum.Supervisor, tree))
    assert is_pid(wait_for_new_pid(CosmoHost.Continuum.NodeSupervisor, nil))
  end

  defp crash_until_down(_ref, 0), do: flunk("the continuum tree never gave up")

  defp crash_until_down(ref, attempts) do
    if pid = Process.whereis(CosmoHost.Continuum.NodeSupervisor) do
      Process.exit(pid, :kill)
    end

    receive do
      {:DOWN, ^ref, :process, _, _} -> :ok
    after
      10 -> crash_until_down(ref, attempts - 1)
    end
  end

  defp wait_for_new_pid(name, old_pid) do
    do_wait(name, old_pid, System.monotonic_time(:millisecond) + 5_000)
  end

  defp do_wait(name, old_pid, deadline) do
    case Process.whereis(name) do
      pid when is_pid(pid) and pid != old_pid ->
        pid

      _ ->
        if System.monotonic_time(:millisecond) > deadline do
          flunk("#{inspect(name)} was not restarted in time")
        end

        Process.sleep(10)
        do_wait(name, old_pid, deadline)
    end
  end
end
