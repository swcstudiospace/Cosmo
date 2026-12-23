# Wave 3 proof — one real episode end-to-end on the live host.
#
# Run on Texas with the dev server environment (ledger + flow live):
#   MIX_ENV=dev mix run scripts/wave3_proof.exs
#
# Drives: kept-tool calls under one correlation -> episode close
# with a verifier outcome -> read-backs (episode row, outcome row,
# efficacy deltas, shadow selection) -> the A-1 demonstration on an
# outcome-typed graph (fail evidence refused, self evidence
# refused, verifier-pass evidence landed) -> a regression check
# that a pre-existing graph shape (no policy) still lands on a
# bare receipt exactly as before.
#
# Prints one JSON object per read-back, prefixed PROOF.

alias OmegaHost.KeptTools
alias OmegaHost.Learning
alias OmegaHost.Learning.{Episodes, Store}
alias OmegaHost.Continuum.Ledger
alias OmegaHost.Harness

defmodule W3Proof do
  def say(label, term), do: IO.puts("PROOF #{label} " <> Jason.encode!(term))

  def unwrap({:ok, v}), do: v
  def unwrap(other), do: raise("unexpected: #{inspect(other)}")
end

stamp = Integer.to_string(:os.system_time(:millisecond))
episode_id = "lc-w3-proof-#{stamp}"

# 1. Tables live.
:ok = Store.ensure_tables()
W3Proof.say("tables", %{"migration" => "applied (IF NOT EXISTS x4)"})

# 2. Open the episode.
{:ok, ep} =
  Learning.open_episode(%{
    "episode_id" => episode_id,
    "task_class" => "ops",
    "surface" => "omega-host",
    "principal" => "wave3-proof-seat",
    "task_shape" => %{
      "summary_hash" => "w3-proof",
      "capability_tags" => ["kept-tools.read", "gate.scan"],
      "target_refs" => []
    }
  })

W3Proof.say("episode_open", ep)

# 3. Genuine work under the correlation: two kept-tool calls + one skill invocation.
{:ok, scan} = KeptTools.run("qua_secret_scan", %{"correlation" => episode_id})
{:ok, roster} = KeptTools.run("lead_roster_status", %{"correlation" => episode_id})
{:ok, _tele} = Learning.record_skill_invocation("omega-verification-receipts", episode_id)
W3Proof.say("work", %{"qua_secret_scan_findings" => scan["findings"], "lead_roster_status" => roster["status"] || roster})

# 4. Close with a verifier-class outcome about the primary artefact.
{:ok, tele_rows} = Ledger.receipts_for_correlation(episode_id, 50)
evidence = tele_rows |> Enum.filter(&String.starts_with?(&1["receipt_id"], "tele-")) |> Enum.map(&("ledger://receipts/" <> &1["receipt_id"]))
true = evidence != []

{:ok, close} =
  Learning.close_episode(episode_id,
    outcome: %{
      "scorer_kind" => "verifier",
      "scorer_id" => "wave3-proof/kept-tool-run",
      "verdict" => "pass",
      "evidence_refs" => evidence,
      "artefact_ref" => "qua_secret_scan",
      "artefact_kind" => "tool",
      "artefact_version" => Learning.default_version(),
      "task_class" => "ops"
    }
  )

W3Proof.say("episode_close", %{
  "state" => close["episode"]["state"],
  "invocations" => close["episode"]["invocations"],
  "duration_ms" => close["episode"]["duration_ms"],
  "outcome_id" => close["outcome"]["outcome_id"],
  "satellite" => close["satellite"]
})

# 5. Read-backs from the ledger itself.
{:ok, ep_row} = Store.fetch_episode(episode_id)
W3Proof.say("episode_row", ep_row)

{:ok, outcomes} = Store.outcomes_for_episode(episode_id)
W3Proof.say("outcome_rows", outcomes)
{:ok, effective} = Learning.effective_outcome(episode_id)
W3Proof.say("effective_outcome", effective)

{:ok, eff_primary} = Store.fetch_efficacy("tool", "qua_secret_scan", Learning.default_version())
{:ok, eff_support} = Store.fetch_efficacy("tool", "lead_roster_status", Learning.default_version())
W3Proof.say("efficacy_primary_full_credit", eff_primary)
W3Proof.say("efficacy_support_quarter_credit", eff_support)

{:ok, consult} = Learning.consult("ops")
W3Proof.say("consult_ranked", consult["ranked"])
W3Proof.say("shadow_selection", consult["shadow_selection"])

# 6. A-1 demonstration on a fresh outcome-typed graph.
graph = "lc-w3-a1-#{stamp}"
:ok = Ledger.register_graph(graph, "Wave 3 A-1 demonstration", "omega-host-learning")
:ok = Store.declare_policy(graph, "outcome-typed")
node = graph <> "/artefact"
{:ok, _} = Harness.propose(graph, "artefact", "A-1 demo node", "omega-host-learning")
{:ok, _} = Harness.activate(node)

# fail-verdict verifier outcome about this node
{:ok, fail_outcome} =
  Learning.record_outcome(%{
    "episode_id" => episode_id,
    "node_id" => node,
    "scorer_kind" => "verifier",
    "scorer_id" => "wave3-proof/a1-demo",
    "verdict" => "fail",
    "evidence_refs" => evidence
  })

fail_attempt = Harness.land(node, "ledger://receipts/" <> fail_outcome["outcome_id"])
W3Proof.say("a1_fail_evidence_land_attempt", %{"result" => inspect(fail_attempt)})

# self-pass outcome — stored, never sufficient
{:ok, self_outcome} =
  Learning.record_outcome(%{
    "episode_id" => episode_id,
    "node_id" => node,
    "scorer_kind" => "self",
    "scorer_id" => "wave3-proof-seat",
    "verdict" => "pass",
    "evidence_refs" => evidence
  })

self_attempt = Harness.land(node, "ledger://receipts/" <> self_outcome["outcome_id"])
W3Proof.say("a1_self_evidence_land_attempt", %{"result" => inspect(self_attempt)})

# verifier-pass outcome — lands
{:ok, pass_outcome} =
  Learning.record_outcome(%{
    "episode_id" => episode_id,
    "node_id" => node,
    "scorer_kind" => "verifier",
    "scorer_id" => "wave3-proof/a1-demo",
    "verdict" => "pass",
    "evidence_refs" => evidence
  })

pass_attempt = Harness.land(node, "ledger://receipts/" <> pass_outcome["outcome_id"])
W3Proof.say("a1_pass_evidence_land_attempt", %{"result" => inspect(pass_attempt)})
{:ok, node_view} = Harness.node(node)
W3Proof.say("a1_node_final", %{"state" => node_view["state"], "evidence_ref" => node_view["evidence_ref"]})

# the refusals are ledgered receipts, not transitions
{:ok, node_receipts} = Harness.receipts(node)
refusals = Enum.filter(node_receipts, &(&1["outcome"] == "GATE_REFUSAL"))
W3Proof.say("a1_refusal_receipts", Enum.map(refusals, & &1["receipt_id"]))

# 7. Regression: a graph with NO declared policy lands on a bare receipt, as before.
plain = "lc-w3-plain-#{stamp}"
:ok = Ledger.register_graph(plain, "Wave 3 regression — existence policy", "omega-host-learning")
pnode = plain <> "/node"
{:ok, _} = Harness.propose(plain, "node", "plain node", "omega-host-learning")
{:ok, _} = Harness.activate(pnode)
bare = hd(evidence)
plain_attempt = Harness.land(pnode, bare)
W3Proof.say("regression_existence_policy_land", %{"ref" => bare, "result" => inspect(plain_attempt)})

# 8. Reconciler verdict over the proof graphs.
W3Proof.say("done", %{"episode" => episode_id, "a1_graph" => graph, "plain_graph" => plain})
