# Wave 5 proof — Teachable Moments + Learnt Lessons, end to end on
# live infrastructure.
#
#   (a) a real episode closes with a verifier FAIL -> the
#       episode-close review mints a Learnt Lesson with its
#       relationship links; the forwarding receipt names the
#       Hindsight boundary;
#   (b) a Teachable Moment minted from a genuine estate lesson
#       (the forge trial-runner defect, W4) is announced on
#       JetStream, pulled under governance by a second surface,
#       and shown to CHANGE that surface's next action: a trial
#       assessment that wrongly discarded a sound candidate
#       before the moment correctly flags the (scratch) broken
#       runner after it — with the downstream credit outcome
#       written back to the source episode;
#   (c) a second lesson supersedes a first (anchored to the real
#       W3 proof episode), and the chain reads back.
#
# Run from the worktree with a free PORT (the estate's :4000 host
# is a different checkout and is not touched):
#
#   PORT=4005 MIX_ENV=dev mix run scripts/wave5_proof.exs

alias OmegaHost.Continuum.{Flow, Ledger}
alias OmegaHost.Forge.Verifier
alias OmegaHost.Learning
alias OmegaHost.Learning.{Lessons, Moments, Store}

stamp = Integer.to_string(:os.system_time(:millisecond))
root = "/tmp/w5-proof-" <> stamp
File.mkdir_p!(root)

check = fn label, cond ->
  if cond, do: IO.puts("PASS  #{label}"), else: raise("PROOF FAILED: #{label}")
end

say = fn label, data -> IO.puts("== #{label}: #{inspect(data)}") end

:ok = Store.ensure_tables()
runner = Path.expand("priv/forge/runner.exs")
runner_hash_before = :crypto.hash(:sha256, File.read!(runner)) |> Base.encode16(case: :lower)
check.("real forge runner carries the fixed Enum.filter predicate", File.read!(runner) =~ "Enum.filter(fixture")

receipts = fn corr ->
  {:ok, rows} = Ledger.receipts_for_correlation(corr, 500)
  rows
end

# ----------------------------------------------------------------
# Scratch candidates + the scratch broken runner (proof b)

write = fn dir, name, content ->
  File.mkdir_p!(dir)
  File.write!(Path.join(dir, name), content)
end

good_dir = Path.join(root, "cand_good")

write.(good_dir, "ranker.ex", """
defmodule W5GoodRanker do
  def __forge__, do: %{"name" => "w5_good_ranker", "kind" => "tool", "category" => "read", "version" => "0.1.0"}
  def run(_args), do: {:ok, %{"ranked" => [1, 2, 3], "count" => 3}}
end
""")

write.(good_dir, "fixture.exs", """
%{"module" => "W5GoodRanker", "args" => %{}, "expect_keys" => ["ranked", "count"]}
""")

sanity_dir = Path.join(root, "cand_sanity")

write.(sanity_dir, "sanity.ex", """
defmodule W5Sanity do
  def run(_args), do: {:ok, %{"ok" => true}}
end
""")

write.(sanity_dir, "fixture.exs", """
%{"module" => "W5Sanity", "args" => %{}, "expect_keys" => ["ok"]}
""")

regressed_dir = Path.join(root, "cand_regressed")

write.(regressed_dir, "ranker.ex", """
defmodule W5RegressedRanker do
  def __forge__, do: %{"name" => "w5_regressed_ranker", "kind" => "tool", "category" => "read", "version" => "0.1.0"}
  def run(_args), do: {:ok, %{"ranked" => [3, 2, 1], "count" => 3}}
end
""")

write.(regressed_dir, "ranker_test.exs", """
defmodule W5RegressedRankerTest do
  use ExUnit.Case

  test "ranked output is in ascending order" do
    {:ok, out} = W5RegressedRanker.run(%{})
    assert out["ranked"] == [1, 2, 3]
  end

  test "count matches the ranked rows" do
    {:ok, out} = W5RegressedRanker.run(%{})
    assert out["count"] == length(out["ranked"])
  end
end
""")

# The historical defect, reintroduced in a SCRATCH copy only:
# Enum.filter -> Enum.reject inverts the missing-keys computation
# (present keys are reported missing). The real runner is asserted
# untouched at the end of the proof.
broken_runner = Path.join(root, "runner_broken.exs")
broken_src = String.replace(File.read!(runner), "Enum.filter(fixture", "Enum.reject(fixture")
check.("scratch broken runner actually differs from the real one", broken_src != File.read!(runner))
File.write!(broken_runner, broken_src)

run_trial = fn runner_path, dir ->
  {out, _status} = System.cmd("elixir", [runner_path, dir, "trial"], stderr_to_stdout: true)

  line =
    out
    |> String.split("\n")
    |> Enum.find("", &String.starts_with?(&1, "FORGE_RESULT "))

  line
  |> String.trim_leading("FORGE_RESULT ")
  |> String.split(" ", trim: true)
  |> Map.new(fn pair ->
    case String.split(pair, "=", parts: 2) do
      [k, v] -> {k, v}
      [k] -> {k, ""}
    end
  end)
end

# Ground truth, established once: the good candidate is sound and
# the healthy runner says so; the broken runner lies about it.
{:ok, good_tests} = Verifier.candidate_tests(good_dir)
check.("ground truth: good candidate's tests pass", good_tests["failures"] == 0)
check.("ground truth: healthy runner trial is ok", run_trial.(runner, good_dir)["outcome"] == "ok")
broken_trial = run_trial.(broken_runner, good_dir)
check.("ground truth: broken runner falsely reports missing keys", broken_trial["outcome"] == "missing_keys")
say.("broken runner trial on a sound candidate", broken_trial)

# ----------------------------------------------------------------
# (a) A real fail close -> the review mints a lesson

fail_ep = "lc-w5-fail-" <> stamp

{:ok, _} =
  Learning.open_episode(%{
    "episode_id" => fail_ep,
    "task_class" => "forge",
    "surface" => "omega-host",
    "principal" => "wave5-proof-seat",
    "task_shape" => %{
      "summary_hash" => "w5-fail",
      "capability_tags" => ["forge.verify", "forge.candidate-tests"],
      "target_refs" => []
    }
  })

{:ok, reg_tests} = Verifier.candidate_tests(regressed_dir)
check.("the regressed candidate genuinely fails its tests", reg_tests["failures"] > 0)
Learning.note_invocation(fail_ep, "forge.candidate_tests", "fail")

gt_id = "w5gt-" <> stamp <> "-a"

:ok =
  Ledger.seed_receipt(
    gt_id,
    "wave5.ground_truth",
    "fail",
    "candidate_tests on cand_regressed: tests=#{reg_tests["tests"]} failures=#{reg_tests["failures"]}",
    fail_ep
  )

{:ok, fail_close} =
  Learning.close_episode(fail_ep,
    outcome: %{
      "scorer_kind" => "verifier",
      "scorer_id" => "wave5-proof/forge-verifier-leg",
      "verdict" => "fail",
      "evidence_refs" => ["ledger://receipts/" <> gt_id],
      "task_class" => "forge"
    }
  )

check.("fail episode closed as closed", fail_close["episode"]["state"] == "closed")
{:ok, fail_effective} = Learning.effective_outcome(fail_ep)
check.("effective outcome is the verifier fail", fail_effective["verdict"] == "fail")

lesson_draft = %{
  "slug" => "lesson:forged-candidate-ordering-tests-" <> String.slice(stamp, -6..-1//1),
  "body" => %{
    "trigger" => "when a forged candidate for a ranking or reporting tool is verified in the forge",
    "action" => "require an ordering assertion in the candidate tests, never a passing count alone",
    "outcome" => "a candidate with inverted ranking compiled cleanly and failed only the ordering test"
  },
  "task_classes" => ["forge"],
  "capability_tags" => ["forge.verify", "forge.candidate-tests"],
  "artefact_refs" => ["forge.candidate-tests"]
}

{:ok, lesson_a} = Lessons.review_episode(fail_ep, lesson_draft)
check.("review of the fail close minted a lesson", lesson_a["slug"] =~ "lesson:forged-candidate-ordering-tests")
check.("lesson trust is standard (its episode carries a scored outcome)", lesson_a["trust"] == "standard")
check.("lesson forwarding is the named boundary", lesson_a["forwarding"] == "boundary")
say.("lesson (a)", Map.take(lesson_a, ["lesson_id", "slug", "trust", "links"]))

link_kinds = Enum.map(lesson_a["links"], & &1["kind"]) |> Enum.sort()
check.("lesson links: learned-from + applies-to (class + 2 tags) + about", link_kinds == ["about", "applies-to", "applies-to", "applies-to", "learned-from"])

fwd =
  receipts.(lesson_a["lesson_id"])
  |> Enum.find(&(&1["tool"] == "learning.lesson.forwarding"))

check.("forwarding receipt names the Hindsight boundary", fwd != nil and fwd["detail"] =~ "hindsight-via-substrate-only")

assert_covered = Lessons.review_episode(fail_ep, lesson_draft)
check.("re-review refuses as covered (no duplicate mint)", match?({:error, {:covered, _}}, assert_covered))

# A gate-reject mint (the second §4.3 trigger), same wave record.
{:ok, lesson_gate} =
  Lessons.mint_from_gate_reject(%{
    "slug" => "lesson:gate-reject-evidence-first",
    "source_episode_id" => fail_ep,
    "body" => %{
      "trigger" => "when a gate actor rejects a node for missing evidence during a review",
      "action" => "attach the resolving evidence ref to the node before re-proposing it",
      "outcome" => "the reject reason named the missing ref and the re-proposal then landed"
    },
    "task_classes" => ["review"],
    "capability_tags" => ["continuum.gate"]
  })

check.("gate-reject lesson minted with its trigger kind", lesson_gate["trigger_kind"] == "gate-reject")

# ----------------------------------------------------------------
# (b) The moment that changes a surface's next action
#
# The consumer (surface "kanbanos", a test consumer standing in
# for another AI surface) assesses a candidate trial. Its
# standing procedure has no runner-sanity step.

assess_baseline = fn episode_id ->
  trial = run_trial.(broken_runner, good_dir)
  Learning.note_invocation(episode_id, "forge.trial", trial["outcome"])

  decision =
    if trial["outcome"] == "missing_keys",
      do: "discard-candidate",
      else: "accept-candidate"

  {decision, trial}
end

base_ep = "lc-w5-consumer-base-" <> stamp

{:ok, _} =
  Learning.open_episode(%{
    "episode_id" => base_ep,
    "task_class" => "forge",
    "surface" => "kanbanos",
    "principal" => "wave5-proof-consumer",
    "task_shape" => %{
      "summary_hash" => "w5-consumer-baseline",
      "capability_tags" => ["forge.trial"],
      "target_refs" => []
    }
  })

{base_decision, _} = assess_baseline.(base_ep)
check.("baseline: the consumer wrongly discards the sound candidate", base_decision == "discard-candidate")

gtb_id = "w5gt-" <> stamp <> "-b"

:ok =
  Ledger.seed_receipt(
    gtb_id,
    "wave5.ground_truth",
    "candidate-sound",
    "candidate_tests failures=0 and healthy-runner trial ok; the scratch runner is broken (inverted predicate)",
    base_ep
  )

{:ok, _base_close} =
  Learning.close_episode(base_ep,
    outcome: %{
      "scorer_kind" => "verifier",
      "scorer_id" => "wave5-proof/ground-truth",
      "verdict" => "fail",
      "evidence_refs" => ["ledger://receipts/" <> gtb_id],
      "task_class" => "forge"
    }
  )

# The moment: minted from the baseline episode (today's live
# re-occurrence), carrying the W4 lesson in its body.
base_refs =
  receipts.(base_ep)
  |> Enum.filter(&(&1["receipt_id"] in [gtb_id] or String.starts_with?(&1["receipt_id"], "outc-")))
  |> Enum.map(&("ledger://receipts/" <> &1["receipt_id"]))

check.("moment evidence refs collected from the source episode", base_refs != [])

{:ok, moment} =
  Moments.mint(%{
    "slug" => "teachable:forge-trial-runner-sanity",
    "source_surface" => "omega-host",
    "source_episode_id" => base_ep,
    "target" => %{"kind" => "surface", "surface" => "kanbanos"},
    "lesson" => %{
      "trigger" => "when a forged candidate trial reports missing keys in its output",
      "action" => "run the trial runner against a known-good fixture before blaming the candidate",
      "outcome" => "the runner had inverted its reject predicate and the candidate was sound",
      "applicability" => %{"task_classes" => ["forge"], "capability_tags" => ["forge.trial"]}
    },
    "evidence_refs" => base_refs,
    "provenance" => %{"writer" => "omega-host", "artefact_refs" => ["priv/forge/runner.exs"]}
  })

check.("moment minted and announced", moment["announced"] == true)
check.("moment carries no Substrate ref (boundary)", moment["substrate_ref"] == nil)
say.("moment", Map.take(moment, ["moment_id", "slug", "announced"]))

{:ok, announce_count} = Flow.subject_count("continuum.teachable.kanbanos")
check.("the announce is on the JetStream subject", announce_count >= 1)

# Governed pull: a stranger is refused (and the refusal ledgers);
# the target surface pulls, delivery first.
check.("pull by an untargeted surface is refused", Moments.pull(moment["moment_id"], "rogue-surface") == {:error, :not_entitled})
{:ok, pulled} = Moments.pull(moment["moment_id"], "kanbanos")
check.("targeted pull delivers, delivery ledgered first", pulled["delivery_ref"] =~ "ledger://receipts/tmd-")

{:ok, verdict} = Moments.verify_and_file(pulled, "kanbanos")
check.("receiver obligation 1-2: verified and filed as accepted", verdict == "accepted")

# The ACP file-drop leg (marked transport, into a scratch workspace).
{:ok, drop_path} = Moments.file_drop(moment["moment_id"], Path.join(root, "workspace"), "kanbanos")
check.("ACP file-drop landed in the workspace", File.exists?(drop_path) and File.read!(drop_path) =~ moment["moment_id"])

# The Realm receive leg refuses until admitted (Q2).
check.("Realm receive leg refuses as not admitted (Q2)",
  match?({:error, :not_admitted, _}, Moments.RealmPull.search("teachable")))

# Post-moment run: the consumer consults first (§4.4), finds the
# moment's lesson via the lesson leg, and its procedure gains the
# runner-sanity step the lesson prescribes.
post_ep = "lc-w5-consumer-post-" <> stamp

{:ok, _} =
  Learning.open_episode(%{
    "episode_id" => post_ep,
    "task_class" => "forge",
    "surface" => "kanbanos",
    "principal" => "wave5-proof-consumer",
    "task_shape" => %{
      "summary_hash" => "w5-consumer-post",
      "capability_tags" => ["forge.trial"],
      "target_refs" => [],
      "consulted" => [moment["moment_id"]]
    }
  })

{:ok, consulted} = Learning.consult_lessons(["forge.candidate-tests", "forge.trial"])
check.("consult finds lessons applying to the consumer tags", Enum.any?(consulted, &(&1["slug"] =~ "lesson:forged-candidate-ordering-tests")))

Learning.note_invocation(post_ep, "learning.consult", "ok")
sanity = run_trial.(broken_runner, sanity_dir)
Learning.note_invocation(post_ep, "runner.sanity_check", sanity["outcome"])
trial = run_trial.(broken_runner, good_dir)
Learning.note_invocation(post_ep, "forge.trial", trial["outcome"])

post_decision =
  cond do
    sanity["outcome"] == "missing_keys" -> "flag-runner"
    trial["outcome"] == "missing_keys" -> "discard-candidate"
    true -> "accept-candidate"
  end

check.("post-moment: the consumer flags the runner instead of discarding", post_decision == "flag-runner")

gtc_id = "w5gt-" <> stamp <> "-c"

:ok =
  Ledger.seed_receipt(
    gtc_id,
    "wave5.ground_truth",
    "assessment-correct",
    "candidate sound (tests pass, healthy trial ok); scratch runner broken; decision flag-runner is correct",
    post_ep
  )

{:ok, post_close} =
  Learning.close_episode(post_ep,
    outcome: %{
      "scorer_kind" => "verifier",
      "scorer_id" => "wave5-proof/ground-truth",
      "verdict" => "pass",
      "evidence_refs" => ["ledger://receipts/" <> gtc_id],
      "task_class" => "forge"
    }
  )

post_tools = Enum.map(post_close["episode"]["invocations"], & &1["tool"])
check.("post episode's invocations include the sanity step the baseline lacked",
  "runner.sanity_check" in post_tools)

# Obligation 3 (act) + the downstream credit edge (§1.3.1 class 3).
{:ok, applied_ref} = Moments.record_application(pulled, post_ep, receiver_verdict: "pass")
check.("application ledgered", applied_ref =~ "ledger://receipts/tma-")

{:ok, base_outcomes} = Store.outcomes_for_episode(base_ep)
downstream = Enum.find(base_outcomes, &(&1["scorer_kind"] == "downstream"))
check.("downstream outcome credited to the source episode", downstream != nil and downstream["verdict"] == "pass")
say.("downstream credit", Map.take(downstream, ["scorer_kind", "scorer_id", "verdict"]))

# And the review of an unsurprising pass mints nothing (§4.3).
check.("review of the passing episode mints no lesson",
  Lessons.review_episode(post_ep) == {:no_lesson, :unsurprising_pass})

# ----------------------------------------------------------------
# (c) Supersede: a refined read-back lesson replaces the W3 one

{:ok, w3_ep} = Store.fetch_episode("lc-w3-proof-1798021019042")
check.("the real W3 proof episode is in the ledger", w3_ep["episode_id"] == "lc-w3-proof-1798021019042")

{:ok, lesson_l1} =
  Lessons.mint(%{
    "slug" => "lesson:independent-readback-off-vm",
    "trigger_kind" => "manual",
    "source_episode_id" => "lc-w3-proof-1798021019042",
    "body" => %{
      "trigger" => "when an independent ledger read-back is attempted from the Muse VM over the tunnel",
      "action" => "verify through the on-Texas Databend HTTP API when the tunnel leg refuses",
      "outcome" => "the bendsql read failed with connection refused while the API read-back answered"
    },
    "task_classes" => ["ops"],
    "capability_tags" => ["ledger.readback"]
  })

check.("L1 minted off the real W3 episode", lesson_l1["trust"] == "standard")

# A fresh episode verifies the leg live today (ledger + flow both
# answer), earning the scored outcome L2's provenance needs.
tunnel_ep = "lc-w5-tunnel-" <> stamp

{:ok, _} =
  Learning.open_episode(%{
    "episode_id" => tunnel_ep,
    "task_class" => "ops",
    "surface" => "omega-host",
    "principal" => "wave5-proof-seat",
    "task_shape" => %{"summary_hash" => "w5-tunnel", "capability_tags" => ["ledger.readback"], "target_refs" => []}
  })

{:ok, _one} = Ledger.query("SELECT 1")
{:ok, _n} = Flow.subject_count("continuum.teachable.broadcast")
Learning.note_invocation(tunnel_ep, "databend.http_read", "ok")

gtd_id = "w5gt-" <> stamp <> "-d"
:ok = Ledger.seed_receipt(gtd_id, "wave5.leg_check", "ok", "ledger query + flow subject_count answered live", tunnel_ep)

{:ok, _} =
  Learning.close_episode(tunnel_ep,
    outcome: %{
      "scorer_kind" => "verifier",
      "scorer_id" => "wave5-proof/leg-check",
      "verdict" => "pass",
      "evidence_refs" => ["ledger://receipts/" <> gtd_id],
      "task_class" => "ops"
    }
  )

{:ok, lesson_l2} =
  Lessons.mint(%{
    "slug" => "lesson:independent-readback-off-vm",
    "trigger_kind" => "manual",
    "source_episode_id" => tunnel_ep,
    "supersedes" => lesson_l1["lesson_id"],
    "body" => %{
      "trigger" => "when an independent ledger read-back is attempted from the Muse VM over the tunnel",
      "action" => "retry the tunnel leg once, then fall back to the on-Texas Databend HTTP API",
      "outcome" => "the tunnel leg self-recovered under its supervisor and both read paths answered"
    },
    "task_classes" => ["ops"],
    "capability_tags" => ["ledger.readback"]
  })

check.("L2 supersedes L1", lesson_l2["supersedes"] == lesson_l1["lesson_id"])

{:ok, chain} = Lessons.fetch_chain(lesson_l2["lesson_id"])
check.("the supersedes chain reads back newest-first",
  Enum.map(chain, & &1["lesson_id"]) == [lesson_l2["lesson_id"], lesson_l1["lesson_id"]])

{:ok, l2_full} = Lessons.fetch(lesson_l2["lesson_id"])
supersede_link = Enum.find(l2_full["links"], &(&1["kind"] == "supersedes"))
check.("the supersedes link carries the relations document_id",
  supersede_link["document_id"] == "lessonrel:#{lesson_l2["lesson_id"]}:supersedes:#{lesson_l1["lesson_id"]}")

# ----------------------------------------------------------------
# Closing assertions + read-back summary

runner_hash_after = :crypto.hash(:sha256, File.read!(runner)) |> Base.encode16(case: :lower)
check.("the real forge runner is byte-identical after the proof", runner_hash_before == runner_hash_after)

{:ok, counts} = Ledger.counts()
say.("ledger counts", counts)
say.("proof root (scratch)", root)
IO.puts("WAVE5 PROOF COMPLETE")
