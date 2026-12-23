# Wave 7 parity P1 retry — the first attempt died at transport
# (the SSH reverse tunnel to the bridge had fallen with its exec
# session). Tunnel re-established detached; this leg re-runs alone.
# Run on Texas with:  mix run scripts/wave7_p1_retry.exs

alias OmegaHost.DispatchWait

case DispatchWait.start_wait(
       "Hello from the Omega Prime Phoenix host (rewrite Wave 7 parity run, P1 retry). Reply with one short sentence beginning with the word HELLO confirming you received this message. Do not use any tools.",
       window_ms: 120_000,
       title: "omega-host W7 parity hello (retry)"
     ) do
  {:ok, %{"node_id" => node_id, "dispatch_id" => dispatch_id}} ->
    IO.puts("P1RETRY|submitted #{dispatch_id} node #{node_id} — watching 120s")
    deadline = System.monotonic_time(:millisecond) + 130_000

    poll = fn poll ->
      w = DispatchWait.status(node_id)

      cond do
        is_nil(w) ->
          IO.puts("P1RETRY|wait vanished")

        w["phase"] in ["landed", "held"] ->
          IO.puts("P1RETRY|final phase=#{w["phase"]} reply=#{inspect(w["reply"])} hold_reason=#{inspect(w["hold_reason"])}")

        System.monotonic_time(:millisecond) > deadline ->
          IO.puts("P1RETRY|still phase=#{w["phase"]} claimed_by=#{inspect(w["claimed_by"])} after the window")

        true ->
          Process.sleep(10_000)
          poll.(poll)
      end
    end

    poll.(poll)

  {:error, why} ->
    IO.puts("P1RETRY|submission refused/failed: #{why}")
end
