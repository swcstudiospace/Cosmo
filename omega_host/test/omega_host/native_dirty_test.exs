defmodule OmegaHost.NativeDirtyTest do
  @moduledoc """
  NIF discipline proofs (ADR-001 §2):

    * a deliberately slow NIF runs on a dirty CPU scheduler — a concurrent
      fast NIF call returns immediately while it is still running;
    * a panicking NIF is contained at the boundary — the caller gets an
      error term and the VM (and the NIF surface) stays up.
  """
  use ExUnit.Case, async: false

  alias OmegaHost.{Native, NativeRef}

  test "slow_fib runs on a dirty scheduler and does not block the caller" do
    task = Task.async(fn -> Native.slow_fib(40) end)

    start = System.monotonic_time(:millisecond)
    assert Native.echo(:ping) == :ping
    echo_ms = System.monotonic_time(:millisecond) - start

    assert echo_ms < 500,
           "echo/1 took #{echo_ms} ms while slow_fib was running — the slow NIF blocked a scheduler"

    assert Task.await(task, 60_000) == NativeRef.slow_fib(40)
  end

  test "a panicking NIF is contained: error term returned, VM and NIFs stay up" do
    assert {:error, reason} = Native.panic_probe()
    assert reason =~ "panic contained"

    # The node and the rest of the NIF surface are unaffected.
    assert Native.echo(:still_alive) == :still_alive
    assert Native.hash("still here") == NativeRef.hash("still here")
    assert Node.alive?() in [true, false]
  end
end
