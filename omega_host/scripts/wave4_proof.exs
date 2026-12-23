# Wave 4 proof — the tool-forge, end to end on live infrastructure.
#
# Forges ONE genuinely new tool (learning_efficacy_report — a
# tool-shaped read over the W3 efficacy tables, which the kept set
# does not have) and ONE skill candidate (learning-ledger-readback),
# plus a throwaway smoke tool to exercise retire. Run with the dev
# server STOPPED (the ledger is shared):
#
#   MIX_ENV=dev mix run scripts/wave4_proof.exs

alias OmegaHost.Continuum.Ledger
alias OmegaHost.Forge
alias OmegaHost.Forge.{Store, Verifier}
alias OmegaHost.Harness
alias OmegaHost.KeptTools
alias OmegaHost.Learning
alias OmegaHost.Learning.Store, as: LStore

check = fn label, cond ->
  if cond, do: IO.puts("PASS  #{label}"), else: raise("PROOF FAILED: #{label}")
end

health = Harness.health()
check.("host health readable (ledger + flow)", is_map(health))
:ok = Store.ensure_tables()

receipts = fn corr ->
  {:ok, rows} = Ledger.receipts_for_correlation(corr, 500)
  rows
end

measure_tests = fn dir ->
  {:ok, measured} = Verifier.candidate_tests(dir)
  measured["tests"] - measured["failures"]
end

metric = fn dir ->
  %{"metric_name" => "candidate_tests_passing", "metric_value" => measure_tests.(dir), "direction" => "higher"}
end

# ------------------------------------------------------------------
# 0. A malformed job is refused before any graph or code exists.

bad_job = %{"kind" => "tool", "name" => "badjob"}
{:error, errors} = Forge.propose_job(bad_job)
check.("malformed job refused by write-time validation", errors != [])

refusal =
  Enum.find(receipts.("lc-forge-tool-badjob"), fn r ->
    r["tool"] == "learning.forge.propose" and r["outcome"] == "refused"
  end)

check.("the refusal itself is ledgered", not is_nil(refusal))

# ------------------------------------------------------------------
# 1. The tool: learning_efficacy_report

tool = "learning_efficacy_report"
graph = "lc-forge-tool-" <> tool

tool_job = %{
  "kind" => "tool",
  "name" => tool,
  "capability" =>
    "Ranks artefact efficacy records (the W3 Beta posteriors) into a report, optionally filtered by task class.",
  "answers_gap" =>
    "W3 shipped the efficacy read side as host functions (Learning.Store.list_efficacy/1, consult/1); no tool in the kept set exposes it, so neither the desk nor an agent can ask for the ranking.",
  "category" => "read",
  "risk_class" => "R0",
  "contract" => %{
    "inputs" => ["task_class (optional)", "limit (optional)", "efficacy_rows (optional, trial injection)"],
    "outputs" => ["count", "rows (ranked, each with score; production rows also carry rank)"]
  },
  "verification_plan" => ["unit_tests", "secret_scan", "supply_chain", "trial_invocation", "host_suite_isolation"]
}

{:ok, proposed} = Forge.propose_job(tool_job)
check.("propose landed directly for an R0 job (validator-cited)", proposed["state"] == "landed")

header = """
defmodule LearningEfficacyReport do
  @moduledoc "Forged tool: ranks artefact efficacy records (W3 tables) into a report."

  def __forge__, do: %{"name" => "learning_efficacy_report", "version" => "0.1.0", "category" => "read"}
"""

live_rows = """
  defp live_rows do
    if Code.ensure_loaded?(OmegaHost.Learning.Store) do
      case OmegaHost.Learning.Store.list_efficacy() do
        {:ok, rows} -> rows
        _ -> []
      end
    else
      []
    end
  end

  defp mean(r), do: r["alpha"] / (r["alpha"] + r["beta"])
end
"""

tool_v1 =
  header <>
    """
      def run(args) do
        rows =
          case args["efficacy_rows"] do
            rows when is_list(rows) -> rows
            _ -> live_rows()
          end

        class = args["task_class"]
        limit = args["limit"] || 10

        ranked =
          rows
          |> Enum.filter(fn r -> is_nil(class) or r["task_class"] == class end)
          |> Enum.map(fn r -> Map.put(r, "score", mean(r)) end)
          |> Enum.sort_by(fn r -> {-r["score"], r["artefact_id"]} end)
          |> Enum.take(limit)

        {:ok, %{"count" => length(ranked), "rows" => ranked}}
      end

    """ <> live_rows

tool_v2 =
  header <>
    """
      def run(args) do
        rows =
          case args["efficacy_rows"] do
            rows when is_list(rows) -> rows
            _ -> live_rows()
          end

        class = args["task_class"]
        limit = args["limit"] || 10

        ranked =
          rows
          |> Enum.filter(fn r -> is_nil(class) or r["task_class"] == class end)
          |> Enum.map(fn r -> Map.put(r, "score", mean(r)) end)
          |> Enum.sort_by(fn r -> {-r["score"], -(r["n"] || 0), r["artefact_id"]} end)
          |> Enum.take(limit)
          |> Enum.with_index(1)
          |> Enum.map(fn {r, i} -> Map.put(r, "rank", i) end)

        {:ok, %{"count" => length(ranked), "rows" => ranked}}
      end

    """ <> live_rows

# v3 regresses: it ranks by the posterior's failure mass.
tool_v3 =
  String.replace(tool_v2, "defp mean(r), do: r[\"alpha\"] / (r[\"alpha\"] + r[\"beta\"])",
    "defp mean(r), do: r[\"beta\"] / (r[\"alpha\"] + r[\"beta\"])")

fixture_rows = """
  @rows [
    %{"artefact_id" => "a_tool", "artefact_kind" => "tool", "version" => "1.0.0", "task_class" => "ops", "alpha" => 3.0, "beta" => 1.0, "n" => 2},
    %{"artefact_id" => "b_tool", "artefact_kind" => "tool", "version" => "1.0.0", "task_class" => "ops", "alpha" => 1.0, "beta" => 3.0, "n" => 2},
    %{"artefact_id" => "c_skill", "artefact_kind" => "skill", "version" => "0.2.0", "task_class" => "docs", "alpha" => 2.0, "beta" => 2.0, "n" => 1}
  ]
"""

tests_v1 = """
ExUnit.start()

defmodule LearningEfficacyReportTest do
  use ExUnit.Case

#{fixture_rows}
  test "ranks by posterior mean, highest first" do
    {:ok, report} = LearningEfficacyReport.run(%{"efficacy_rows" => @rows})
    assert Enum.map(report["rows"], & &1["artefact_id"]) == ["a_tool", "c_skill", "b_tool"]
  end

  test "filters by task class" do
    {:ok, report} = LearningEfficacyReport.run(%{"efficacy_rows" => @rows, "task_class" => "docs"})
    assert Enum.map(report["rows"], & &1["artefact_id"]) == ["c_skill"]
  end

  test "honours the limit" do
    {:ok, report} = LearningEfficacyReport.run(%{"efficacy_rows" => @rows, "limit" => 1})
    assert report["count"] == 1
  end
end
"""

tests_v2 =
  String.replace(tests_v1, "  test \"honours the limit\" do", """
  test "includes a 1-based rank" do
    {:ok, report} = LearningEfficacyReport.run(%{"efficacy_rows" => @rows})
    assert Enum.map(report["rows"], & &1["rank"]) == [1, 2, 3]
  end

  test "breaks mean ties by observation count" do
    tied = [
      %{"artefact_id" => "young", "artefact_kind" => "tool", "version" => "1.0.0", "task_class" => "ops", "alpha" => 2.0, "beta" => 2.0, "n" => 1},
      %{"artefact_id" => "seasoned", "artefact_kind" => "tool", "version" => "1.0.0", "task_class" => "ops", "alpha" => 4.0, "beta" => 4.0, "n" => 6}
    ]

    {:ok, report} = LearningEfficacyReport.run(%{"efficacy_rows" => tied})
    assert Enum.map(report["rows"], & &1["artefact_id"]) == ["seasoned", "young"]
  end

  test "honours the limit" do
""")

dir = Forge.staging_dir(graph)

tool_fixture = """
%{
  "module" => "LearningEfficacyReport",
  "args" => %{"efficacy_rows" => [
    %{"artefact_id" => "a_tool", "artefact_kind" => "tool", "version" => "1.0.0", "task_class" => "ops", "alpha" => 3.0, "beta" => 1.0, "n" => 2},
    %{"artefact_id" => "b_tool", "artefact_kind" => "tool", "version" => "1.0.0", "task_class" => "ops", "alpha" => 1.0, "beta" => 3.0, "n" => 2}
  ]},
  "expect_keys" => ["count", "rows"]
}
"""

{:ok, _} = Forge.write(graph, %{tool <> ".ex" => tool_v1, tool <> "_test.exs" => tests_v1, "fixture.exs" => tool_fixture})
{:ok, run1} = Forge.keep(graph, metric.(dir))
check.("iteration 1 kept (3 candidate tests passing)", run1["metric_value"] == 3)

{:ok, _} = Forge.write(graph, %{tool <> ".ex" => tool_v2, tool <> "_test.exs" => tests_v2})
{:ok, run2} = Forge.keep(graph, metric.(dir))
check.("iteration 2 kept (5 candidate tests passing — a better metric)", run2["metric_value"] == 5)
ref_v2 = Verifier.candidate_ref(dir)

{:ok, _} = Forge.write(graph, %{tool <> ".ex" => tool_v3})
passing_v3 = measure_tests.(dir)
check.("iteration 3 regressed (fewer passing tests)", passing_v3 < 5)
{:ok, _} = Forge.discard(graph, %{"metric_name" => "candidate_tests_passing", "metric_value" => passing_v3, "direction" => "higher"})
check.("discard reset the candidate to the kept v2 bytes", Verifier.candidate_ref(dir) == ref_v2)

summary = OmegaHost.Forge.Runs.summary(elem(Store.runs_for_graph(graph), 1))
check.("run ledger: 2 kept, 1 discarded", summary["kept"] == 2 and summary["discarded"] == 1)

{:ok, verify_outcome, report} = Forge.verify(graph)
check.("verify passed on the deterministic join", report["verdict"] == "pass")
check.("verify outcome is verifier-class", verify_outcome["scorer_kind"] == "verifier")
{:ok, states} = Forge.stage_states(graph)
check.("write and verify landed on the verifier outcome", states["write"] == "landed" and states["verify"] == "landed")

{:gated, _} = Forge.register(graph)
{:ok, registered} = Forge.register_answer(graph, "approve", "wave4 proof: §7.4 register in shadow")
check.("register landed; the tool is in shadow", registered["registry_state"] == "shadow")

{:error, refusal_msg} = KeptTools.run(tool, %{})
check.("the production path refuses a shadow tool", String.contains?(refusal_msg, "shadow"))

# Three shadow trial episodes, each closed with a verifier outcome
# crediting the artefact — the shadow evidence promotion reads.
# (The W3 episode pattern: the episode id is the correlation; the
# close carries the crediting outcome.)
stamp = :os.system_time(:millisecond)

for i <- 1..3 do
  episode_id = "lc-forge-trial-#{tool}-#{i}-#{stamp}"

  {:ok, _} =
    Learning.open_episode(%{
      "episode_id" => episode_id,
      "task_class" => "forge-trial",
      "surface" => "omega-host",
      "principal" => "wave4-proof-seat",
      "task_shape" => %{
        "summary_hash" => "w4-trial-#{i}",
        "capability_tags" => ["forge.trial"],
        "target_refs" => []
      }
    })

  {:ok, trial_report} = Forge.trial_invoke(tool, %{}, episode_id)
  check.("trial #{i} ran through the trial path", trial_report["count"] >= 1)

  tele =
    Enum.find(receipts.(episode_id), fn r -> r["tool"] == tool and String.starts_with?(r["receipt_id"], "tele-") end)

  check.("trial #{i} ledgered telemetry", not is_nil(tele))

  {:ok, _} =
    Learning.close_episode(episode_id,
      outcome: %{
        "scorer_kind" => "verifier",
        "scorer_id" => "forge-trial",
        "verdict" => "pass",
        "evidence_refs" => ["ledger://receipts/" <> tele["receipt_id"]],
        "artefact_ref" => tool,
        "artefact_kind" => "tool",
        "artefact_version" => "0.1.0",
        "task_class" => "forge-trial"
      }
    )
end

{:ok, efficacy} = LStore.fetch_efficacy("tool", tool, "0.1.0")
check.("efficacy after trials: n=3 (primary credit), still provisional", efficacy["n"] == 3 and efficacy["state"] == "provisional")
check.("shadow invocations counted (n_shadow=3)", efficacy["n_shadow"] == 3)

{:error, {:waiver_required, _}} = Forge.promote(graph)
check.("promotion without a waiver refuses (n=3 < 5, not established)", true)

waiver = %{
  "by" => "wave4-proof (gate actor)",
  "reason" => "efficacy n=3 after three clean scored shadow trials; the §5.1 waiver path, named here rather than silently lowered"
}

{:gated, _} = Forge.promote(graph, waiver: waiver)
{:ok, promoted} = Forge.promote_answer(graph, "approve", "wave4 proof: promote over the ledgered waiver")
check.("promote landed through the gate", promoted["registry_state"] == "promoted")

{:ok, prod_report} = KeptTools.run(tool, %{"correlation" => "wave4-proof-prod"})
check.("production-path invocation of the promoted tool works", prod_report["count"] >= 1)
check.("production rows are ranked with scores", hd(prod_report["rows"])["score"] >= List.last(prod_report["rows"])["score"])

prod_tele =
  Enum.find(receipts.("wave4-proof-prod"), fn r ->
    r["tool"] == tool and String.starts_with?(r["receipt_id"], "tele-") and r["outcome"] == "ok"
  end)

check.("the production invocation's receipt is in the ledger", not is_nil(prod_tele))

# ------------------------------------------------------------------
# 2. The skill: learning-ledger-readback

skill = "learning-ledger-readback"
skill_graph = "lc-forge-skill-" <> skill

skill_job = %{
  "kind" => "skill",
  "name" => skill,
  "capability" =>
    "Guides an agent through reading a learning episode back from the continuum ledger: outcomes, efficacy, and the receipts behind each claim.",
  "answers_gap" =>
    "W3 shipped the read side as host functions; no skill teaches an agent to assemble the readback in the right order with the right scepticism.",
  "category" => "read",
  "risk_class" => "R0",
  "contract" => %{
    "frontmatter" => %{
      "name" => skill,
      "description" =>
        "Read a learning episode back from the continuum ledger — its outcomes, the efficacy it moved, and the receipts that prove each claim."
    },
    "body_outline" => ["When to use", "The readback sequence", "Worked example"]
  },
  "verification_plan" => ["frontmatter_parse", "content_policy", "trial_invocation"]
}

skill_md = """
---
name: learning-ledger-readback
description: Read a learning episode back from the continuum ledger — its outcomes, the efficacy it moved, and the receipts that prove each claim.
---

# Learning Ledger Readback

## When to use

Use this skill when asked what the host learnt from an episode, why an
artefact's efficacy moved, or whether a claimed outcome is real. The
ledger is the only source of truth: never answer from memory of the
conversation when the episode can be read back.

## The readback sequence

1. Fetch the episode and name its task class and correlation.
2. List its outcomes. Read verdicts with their scorer kinds: a
   verifier or gate verdict is evidence; a self verdict is a claim.
3. For any outcome you rely on, resolve its evidence refs — an
   outcome whose evidence does not resolve is unverifiable, and is
   reported as such, never upgraded.
4. Read the efficacy records the episode touched and report alpha,
   beta, n and the decayed mean, with the capped-prior note for
   young records.
5. Close with the receipts: cite the receipt ids behind each claim
   so the readback itself can be audited.

## Worked example

An episode closed with a verifier pass cites its telemetry receipts
as evidence; the primary artefact's efficacy record shows the credit
at full weight, with any supporters at the 0.25 share.
"""

{:ok, _} = Forge.propose_job(skill_job)
{:ok, _} = Forge.write(skill_graph, %{"SKILL.md" => skill_md})
{:ok, skill_outcome, skill_report} = Forge.verify(skill_graph)
check.("skill verify passed (frontmatter + content policy + trial leg)", skill_report["verdict"] == "pass" and skill_outcome["scorer_kind"] == "verifier")

{:held_external_gate, handoff} = Forge.register(skill_graph)
check.("skill register held on the named external gate (Substrate propose→PR)", is_binary(handoff["handoff_receipt"]))
{:ok, skill_row} = Store.registry_for(skill)
check.("skill is nevertheless registered in shadow on the host leg", skill_row["state"] == "shadow")
{:ok, skill_states} = Forge.stage_states(skill_graph)
check.("skill register node is HELD, not landed", skill_states["register"] == "held")

{:ok, skill_trial} = Forge.trial_invoke(skill, %{}, "wave4-skill-trial")
check.("skill trial invocation loads it through the trial path", skill_trial["loaded"] == true)

# ------------------------------------------------------------------
# 3. Retire, exercised on a throwaway tool.

smoke = "forge_smoke_ping"
smoke_graph = "lc-forge-tool-" <> smoke

smoke_job = %{
  "kind" => "tool",
  "name" => smoke,
  "capability" => "Answers a ping with a pong; exists to exercise the forge's retire leg.",
  "answers_gap" => "The retire stage needs one end-to-end exercise on an artefact nobody keeps.",
  "category" => "read",
  "risk_class" => "R0",
  "contract" => %{"inputs" => [], "outputs" => ["pong"]},
  "verification_plan" => ["unit_tests", "secret_scan", "supply_chain", "trial_invocation", "host_suite_isolation"]
}

smoke_module = """
defmodule ForgeSmokePing do
  def __forge__, do: %{"name" => "forge_smoke_ping", "version" => "0.1.0", "category" => "read"}
  def run(_args), do: {:ok, %{"pong" => true}}
end
"""

smoke_tests = """
ExUnit.start()

defmodule ForgeSmokePingTest do
  use ExUnit.Case

  test "pongs" do
    assert {:ok, %{"pong" => true}} = ForgeSmokePing.run(%{})
  end
end
"""

{:ok, _} = Forge.propose_job(smoke_job)
smoke_fixture = """
%{"module" => "ForgeSmokePing", "args" => %{}, "expect_keys" => ["pong"]}
"""

{:ok, _} = Forge.write(smoke_graph, %{smoke <> ".ex" => smoke_module, smoke <> "_test.exs" => smoke_tests, "fixture.exs" => smoke_fixture})
{:ok, _} = Forge.keep(smoke_graph, metric.(Forge.staging_dir(smoke_graph)))
{:ok, _, _} = Forge.verify(smoke_graph)
{:gated, _} = Forge.register(smoke_graph)
{:ok, _} = Forge.register_answer(smoke_graph, "approve", "wave4 proof: smoke tool into shadow")

{:gated, _} = Forge.retire(smoke_graph, reason: "wave4 proof: the retire leg exercised on a throwaway artefact")
{:ok, retired} = Forge.retire_answer(smoke_graph, "approve", "wave4 proof: retire the smoke tool")
check.("retire landed through its gate; the artefact is archived", retired["registry_state"] == "archived")

{:error, _} = KeptTools.run(smoke, %{})
check.("an archived artefact is not invocable on the production path", true)

# ------------------------------------------------------------------
# 4. Read back every stage from the ledger.

{:ok, final_states} = Forge.stage_states(graph)
IO.puts("\n== forged tool graph #{graph} ==")
IO.inspect(final_states, label: "stage states")

trail =
  receipts.(graph)
  |> Enum.reverse()
  |> Enum.map(fn r -> {r["tool"], r["outcome"]} end)

IO.inspect(trail, label: "receipt trail (oldest first)")

{:ok, stage_outcomes} = LStore.outcomes_for_episode(graph)
IO.inspect(Enum.map(stage_outcomes, &{&1["node_id"], &1["scorer_kind"], &1["verdict"]}), label: "stage outcomes")

{:ok, final_efficacy} = LStore.fetch_efficacy("tool", tool, "0.1.0")

IO.inspect(
  Map.take(final_efficacy, ["alpha", "beta", "n", "n_shadow", "state"]),
  label: "efficacy (learning_efficacy_report 0.1.0)"
)

{:ok, registry} = Store.list_registry()
IO.inspect(Enum.map(registry, &{&1["artefact_id"], &1["state"]}), label: "forge registry")

check.(
  "tool graph: propose/write/verify/register/promote landed",
  Enum.all?(["propose", "write", "verify", "register", "promote"], &(final_states[&1] == "landed"))
)

IO.puts("\nWAVE 4 PROOF COMPLETE")
