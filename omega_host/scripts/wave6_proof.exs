# Wave 6 proof — self-suggestion, skills-from-sessions and
# Magic Words, end to end on live infrastructure.
#
#   (1) THE PLUME SHAPE (safe target): an episode opens needing
#       capabilities the inventory does not hold (market-data.read,
#       trading.scan — read-shaped only, nothing executes). The
#       episode-open hook raises suggestion nodes; one is read
#       back with its risk class and converted into a forge
#       PROPOSAL — propose lands on the validator, write stays
#       proposed. No landing is faked.
#   (2) SKILLS-FROM-SESSIONS: the review pass runs over the
#       real closed-episode history (W3/W4/W5 episodes) and
#       produces at least one skill proposal into the forge —
#       the W5 consumer episode that ran a three-tool sequence
#       with no skill loaded becomes the create candidate.
#   (3) MAGIC WORDS: the registry is seeded (two words), and a
#       multi-trigger prompt in Ove's example shape is parsed on
#       the host surface; the parse receipt is read back from
#       the ledger with each trigger bound to its clause and
#       capability, and an unregistered #word shown inert.
#   Plus: the stale-lesson detector over a consulted moment past
#   its reverify_after, and the W3 remainder — a host skill load
#   records its invocation telemetry.
#
# Run from the worktree with a free PORT (the estate's :4000 host
# is a different checkout and is not touched):
#
#   PORT=4006 MIX_ENV=dev mix run scripts/wave6_proof.exs

alias OmegaHost.Continuum.Ledger
alias OmegaHost.{Forge, Harness, Skills}
alias OmegaHost.Learning
alias OmegaHost.Learning.{Store, Suggest, Words}

stamp = Integer.to_string(:os.system_time(:millisecond))

check = fn label, cond ->
  if cond, do: IO.puts("PASS  #{label}"), else: raise("PROOF FAILED: #{label}")
end

say = fn label, data -> IO.puts("== #{label}: #{inspect(data)}") end

:ok = Store.ensure_tables()

receipts = fn corr ->
  {:ok, rows} = Ledger.receipts_for_correlation(corr, 500)
  rows
end

decode = fn row ->
  case Jason.decode(row["detail"] || "") do
    {:ok, payload} -> payload
    _ -> %{}
  end
end

# ----------------------------------------------------------------
# The registry seed (Magic Words, addendum point 4)

{:ok, seed_results} = Words.seed()
say.("seed", seed_results)
check.("both seed words registered (or already present from an earlier run)",
  length(seed_results) == 2 and Enum.all?(seed_results, &is_binary(&1["word_id"])))

{:ok, registered_words} = Words.list()
check.("the registry holds exactly the seeded vocabulary",
  Enum.sort(Enum.map(registered_words, & &1["word_id"])) == ["gsd-poteto", "trackplan"])

{:ok, word_efficacy} = Store.fetch_efficacy("word", "gsd-poteto", "1.0.0")
check.("words are artefacts: the seed word carries a W3 efficacy record", word_efficacy["n"] == 0)
say.("word efficacy (born, unscored)", Map.take(word_efficacy, ["artefact_kind", "artefact_id", "alpha", "beta", "n"]))

# ----------------------------------------------------------------
# Proof 3 — the parse receipt (Magic Words, addendum points 1–3)

prompt =
  "Please do both of these. #GSDPoteto Program our codebases code quality and programming patterns " <>
    "State-of-the-Art, Best-in-Class, Production-Grade and Enterprise-Ready, and #MakeItSo please also " <>
    "#TrackPlan program our Linear Issues and Sub Issues through Notion for the outstanding milestones."

{:ok, parsed} = Learning.parse_prompt(prompt, principal: "wave6-proof", correlation: "wave6-proof-parse")
check.("two triggers bound", parsed["trigger_count"] == 2)
check.("the >1-trigger receipt rule fired", parsed["receipt_required"] == true and is_binary(parsed["receipt_id"]))
check.("the unregistered word is inert, not a trigger",
  Enum.map(parsed["inert"], & &1["text"]) == ["#MakeItSo"])

{:ok, single} = Learning.parse_prompt("Just run it /gsd-poteto style.", principal: "wave6-proof")
check.("a single trigger does not REQUIRE a receipt (the addendum's rule is >1)",
  single["trigger_count"] == 1 and single["receipt_required"] == false)

parse_rows =
  Enum.filter(receipts.("wave6-proof-parse"), &(&1["tool"] == "learning.magic_words.parse" and &1["receipt_id"] == parsed["receipt_id"]))

check.("this run's parse receipt was ledgered", length(parse_rows) == 1)
receipt_payload = decode.(hd(parse_rows))
say.("parse receipt (read back)", receipt_payload)

[first_trigger, second_trigger] = receipt_payload["triggers"]
check.("receipt: trigger 1 is #GSDPoteto -> core-dispatch, clause carries the code-quality work",
  first_trigger["word_id"] == "gsd-poteto" and first_trigger["capability"]["kind"] == "core-dispatch" and
    first_trigger["clause"] =~ "code quality")
check.("receipt: the inert word stayed inside clause 1's text (it did not cut the clause)",
  first_trigger["clause"] =~ "#MakeItSo")
check.("receipt: trigger 2 is #TrackPlan -> tracking-materialise, clause carries the tracking work",
  second_trigger["word_id"] == "trackplan" and second_trigger["capability"]["kind"] == "tracking-materialise" and
    second_trigger["clause"] =~ "Linear Issues and Sub Issues")
check.("receipt: the inert word is recorded as inert", receipt_payload["inert"] |> Enum.map(& &1["text"]) == ["#MakeItSo"])

# ----------------------------------------------------------------
# Proof 1 — the Plume shape: suggestion at open, forge proposal

plume_ep = "lc-w6-plume-" <> stamp

{:ok, _ep} =
  Learning.open_episode(%{
    "episode_id" => plume_ep,
    "surface" => "omega-host",
    "principal" => "wave6-proof",
    "task_class" => "trading-read",
    "task_shape" => %{
      "summary" => "connect to Plume and scan for trading opportunities (read-only scan, safe target)",
      "capability_tags" => ["market-data.read", "trading.scan"]
    }
  })

suggest_graph = Suggest.graph_id(plume_ep)
suggestion_rows = Enum.filter(receipts.(suggest_graph), &(&1["tool"] == "learning.suggestion"))
suggestions = Enum.map(suggestion_rows, decode)
say.("suggestions raised at episode open", Enum.map(suggestions, &Map.take(&1, ["capability_tag", "risk_class", "proposed_action", "node_id"])))

check.("the open hook raised both missing-capability suggestions", length(suggestions) == 2)

check.("both are R0 (read-shaped) forge proposals",
  Enum.all?(suggestions, &(&1["gap_kind"] == "missing-capability" and &1["risk_class"] == "R0" and &1["proposed_action"] == "forge")))

check.("the suggestion nodes LANDED on the suggestion graph (proposal with evidence, not an action)",
  Enum.all?(suggestions, fn s ->
    {:ok, view} = Harness.node(s["node_id"])
    view["state"] == "landed"
  end))

plume_suggestion = Enum.find(suggestions, &(&1["capability_tag"] == "market-data.read"))

conversion =
  case Suggest.to_forge_proposal(plume_suggestion) do
    {:ok, _} -> :fresh
    {:gated, _} -> :fresh
    # The forge graph is one-per-artefact: an earlier proof run
    # already converted this suggestion shape. The proposal
    # stands — the stage assertions below are the check.
    {:refused, _why} -> :already_proposed
    {:error, {:not_forgeable, _}} -> raise("PROOF FAILED: the Plume suggestion was not forgeable")
    other -> raise("PROOF FAILED: unexpected conversion result #{inspect(other)}")
  end

say.("conversion", conversion)
forge_graph = "lc-forge-tool-market_data_read"
{:ok, stage_states} = Forge.stage_states(forge_graph)
say.("forge stages for the converted proposal", stage_states)
check.("the forge proposal exists: propose landed on the validator", stage_states["propose"] == "landed")
check.("nothing landed beyond the proposal — write is still proposed", stage_states["write"] == "proposed")

if conversion == :fresh do
  check.("the conversion itself is ledgered against the suggestion graph",
    Enum.any?(receipts.(suggest_graph), &(&1["tool"] == "learning.suggestion.forge_proposal")))
end

{:ok, _closed} = Learning.close_episode(plume_ep)
check.("closing the episode re-raised nothing (the gap is recorded once)",
  length(Enum.filter(receipts.(suggest_graph), &(&1["tool"] == "learning.suggestion"))) == 2)

# ----------------------------------------------------------------
# The stale-lesson source: a consulted moment past reverify_after

{:ok, moment} =
  Learning.mint_moment(%{
    "slug" => "teachable:stale-readback-note",
    "source_surface" => "omega-host",
    "source_episode_id" => plume_ep,
    "target" => %{"kind" => "broadcast"},
    "lesson" => %{
      "trigger" => "when a proof reads ledger state back through a scratch host process",
      "action" => "re-verify the readback path against the current host build before trusting it",
      "outcome" => "the scratch readback matched the production ledger exactly once re-verified",
      "applicability" => %{"task_classes" => ["ops"], "capability_tags" => ["ledger.readback"]}
    },
    "evidence_refs" => ["ledger://receipts/" <> parsed["receipt_id"]],
    "reverify_after" => "2026-12-01T00:00:00.000Z"
  })

stale_ep = "lc-w6-stale-" <> stamp

{:ok, _ep2} =
  Learning.open_episode(%{
    "episode_id" => stale_ep,
    "surface" => "omega-host",
    "principal" => "wave6-proof",
    "task_class" => "ops",
    "task_shape" => %{"capability_tags" => [], "consulted" => ["moment:" <> moment["moment_id"]]}
  })

stale_rows =
  receipts.(Suggest.graph_id(stale_ep))
  |> Enum.filter(&(&1["tool"] == "learning.suggestion"))
  |> Enum.map(decode)

say.("stale suggestion", stale_rows)
check.("a consulted moment past its reverify_after raised a stale-lesson review suggestion",
  length(stale_rows) == 1 and hd(stale_rows)["gap_kind"] == "stale-lesson" and hd(stale_rows)["proposed_action"] == "review")

{:ok, _closed2} = Learning.close_episode(stale_ep)

# ----------------------------------------------------------------
# Proof 2 — skills-from-sessions over the real closed history

{:ok, reviews} = Learning.review_closed_episodes()
say.("reviews run", length(reviews))

consumer = Enum.find(reviews, &(&1["episode_id"] == "lc-w5-consumer-post-1798023313448"))
check.("the W5 consumer episode was reviewed", consumer != nil)
say.("consumer review", consumer)
check.("the review drafted the create candidate from the episode's own tool sequence",
  consumer["decision"]["skill_action"] == "create" and consumer["skill_result"]["skill"] == "forge-trial-procedure")

{:ok, skill_stages} = Forge.stage_states("lc-forge-skill-forge-trial-procedure")
say.("forge stages for the session-review skill proposal", skill_stages)
check.("the skill proposal is IN the forge (propose landed, R0)", skill_stages["propose"] == "landed")

check.("the review is receipted against the episode itself",
  Enum.any?(receipts.("lc-w5-consumer-post-1798023313448"), &(&1["tool"] == "learning.session_review")))

fail_reviews =
  Enum.filter(reviews, fn r ->
    lr = r["lesson_result"] || %{}
    Map.has_key?(lr, "minted") or Map.has_key?(lr, "covered_by")
  end)

check.("the fail episodes' lesson leg fired or found coverage (no silent gap)",
  fail_reviews != [])
say.("lesson-leg reviews", Enum.map(fail_reviews, &Map.take(&1, ["episode_id", "lesson_result"])))

# ----------------------------------------------------------------
# The W3 remainder — skill loading records invocation telemetry

corr = "wave6-proof-skill-" <> stamp
{:ok, loaded} = Skills.read("omega-verification-receipts", corr)
check.("the carried skill loaded", loaded["entry"]["name"] == "omega-verification-receipts")

skill_rows = receipts.(corr)
check.("the load wrote a tele- invocation row under the caller's correlation",
  Enum.any?(skill_rows, &(&1["tool"] == "skill:omega-verification-receipts")))
say.("skill invocation rows", Enum.map(skill_rows, & &1["tool"]))

IO.puts("\nWAVE 6 PROOF COMPLETE — all checks passed (stamp #{stamp})")
