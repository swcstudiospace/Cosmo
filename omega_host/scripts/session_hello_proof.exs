# W2 Session Provider hello proof — run with:
#   mix run scripts/session_hello_proof.exs
#
# Requests ONE agent turn through the estate's existing session surface
# (KanbanOS bridge, provider muse-session-provider — ADR-001 §3) and
# prints the completed dispatch + the model's reply as a JSON receipt.
# No provider API credentials, no host CLI, no new dispatch path.

prompt =
  "Hello from the Omega Prime Phoenix host running on Texas (rewrite Wave 2 " <>
    "Session Provider hello proof). Reply with one short sentence beginning " <>
    "with the word HELLO confirming that you received this message. Do not use any tools."

case OmegaHost.SessionProvider.hello(prompt, timeout_ms: 600_000) do
  {:ok, result} ->
    events = result.events |> List.wrap()

    IO.puts(
      Jason.encode!(%{
        proof: "session_provider_hello",
        dispatch_id: result.dispatch_id,
        status: result.status,
        reply: result.reply,
        event_count: length(events)
      })
    )

  {:error, reason} ->
    IO.puts(
      Jason.encode!(%{proof: "session_provider_hello", error: inspect(reason)})
    )

    System.halt(3)
end
