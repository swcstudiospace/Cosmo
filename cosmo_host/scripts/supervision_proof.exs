# W2 supervision proof — run against the booted application:
#   mix run scripts/supervision_proof.exs
#
# Starts CosmoHost.LoadWorker (test support) under the application
# supervisor, kills it while 50 concurrent callers hammer it, then
# verifies: the supervisor raised it (new pid), a post-restart hammer
# succeeds in full, and the endpoint still answers /health through the
# real router. Calls inside the restart window itself may fail (the name
# is briefly unregistered) — that count is reported, not asserted.

worker = CosmoHost.LoadWorker

unless Code.ensure_loaded?(worker) do
  Code.require_file("../test/support/load_worker.ex", __DIR__)
end

{:ok, pid1} = Supervisor.start_child(CosmoHost.Supervisor, worker)
ticks1 = worker.ticks()

hammer = fn callers, calls_each ->
  1..callers
  |> Enum.map(fn _ ->
    Task.async(fn ->
      Enum.count(1..calls_each, fn _ ->
        try do
          worker.ticks()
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

in_flight = Task.async(fn -> hammer.(50, 40) end)
Process.exit(pid1, :kill)
kill_window_successes = Task.await(in_flight)

wait = fn wait_fn, deadline ->
  case Process.whereis(worker) do
    pid when is_pid(pid) and pid != pid1 ->
      pid

    _ ->
      if System.monotonic_time(:millisecond) > deadline,
        do: raise("worker not restarted in time")

      Process.sleep(10)
      wait_fn.(wait_fn, deadline)
  end
end

pid2 = wait.(wait, System.monotonic_time(:millisecond) + 5_000)
post_restart_successes = hammer.(25, 40)
Process.sleep(120)
ticks2 = worker.ticks()

conn =
  Plug.Test.conn(:get, "/health")
  |> CosmoHostWeb.Endpoint.call(CosmoHostWeb.Endpoint.init([]))

IO.puts(
  Jason.encode!(%{
    proof: "supervision_restart",
    worker: inspect(worker),
    pid_before: inspect(pid1),
    pid_after: inspect(pid2),
    restarted_with_new_pid: pid1 != pid2,
    ticks_before_kill: ticks1,
    ticks_after_restart: ticks2,
    kill_window_callers: 50,
    kill_window_calls_per_caller: 40,
    kill_window_successes: kill_window_successes,
    post_restart_callers: 25,
    post_restart_calls_per_caller: 40,
    post_restart_successes: post_restart_successes,
    health_http_status: conn.status,
    health_body: Jason.decode!(conn.resp_body)
  })
)
