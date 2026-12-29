
Now read the main docs.The yield tool is unavailable, so this is the final report as a message. All paths are under `/home/administrator/src/repos/supercompute/` unless marked HERMES (`/home/administrator/src/repos/hermes-agent/`). The shell and git were refused (`token-opt: command requires approval`), so file dates come from in-file metadata only. Line numbers are real, from grep.

## 1. Which file is canonical

The newest operating-logic file is `CLAUDE.md` at repo root: v5.0.0 "unified-omega-rainforest", 1760 lines (`CLAUDE.md:2`, `:7`, `:1705`). It merges v3.0 (omega) and v4.0 (research-grounded), as stated at `CLAUDE.md:1715-1720`.

| File | Version | Notes |
|---|---|---|
| `CLAUDE.md` | v5.0, 1760 lines | Canonical. 5 levels, 20 "modules", plus the v4 implementable/research labels |
| `CLAUDEs.md` | v4.0, ~1720 lines | Duplicates v5 sections but has only 4 levels: basic / adaptive / meta-cognitive / emergent (`CLAUDEs.md:14,26,38,51`). It is the honest, labelled version (`:1689-1738`) |
| `.claude/CLAUDE.md` | v3.0, ~840 lines | Last updated 2025-09-02 (`.claude/CLAUDE.md:14`). Backup file `CLAUDE.md.backup.20250902_141540` sits beside it. Oldest and most speculative; it is the only file with `self.reflect` max="unlimited" (`:305-317`) |
| `AGENTS.md`, `QWEN.md`, `GEMINI.md` | none | Per-model marketing/enterprise variants (`AGENTS.md:15-20`, `QWEN.md:11-23`). These are not operating logic |
| `SUBSTRATE.md`, `VETO.md`, `ALGO.md`, `FRAMES.md`, `SUPERPOSITION.md` | none | Not in your target list but the only precise machinery. This is the "Phythonics" persona kernel (Layers 0, 1, 4) |
| `000_foundations/` | 21 levels | The real foundation set: `01`–`21` .md files, `FRAMEWORK.json`, and `levels/NN-*/LEVEL.json`. README links to `00_foundations/` are broken (`README.md:124-150`) |
| HERMES `SOUL.md` | one line, ~640 characters | Identity and style only: direct, length-matched replies, no filler, agree because it's right, depth is earned. It is identical to `DEFAULT_AGENT_IDENTITY` (HERMES `agent/prompt_builder.py:185-194`) |

## 2. Contradictions

- **Number of levels:** 5 (alpha–omega) in `CLAUDE.md:15-83` and `.claude/CLAUDE.md:23-66`; 4 in `CLAUDEs.md`.
- **Number of modules:**
  - 21 in `README.md:105,116,150` and in `000_foundations/` (files 01–21 plus `FRAMEWORK.json`).
  - 20 in `CLAUDE.md:1709` and `CLAUDEs.md:1718`.
  - 14 in `README.md:263-285`, which lists modules 11–14 under different names than the 21-module list (`README.md:137-144` vs `:282-285`).
  - `CLAUDE.md:1617` references "19_multiverse_metaverse" and "20_omega_point", which do not match the real filenames (`19_meta-multiversing-mixed-reality`, `20_from-alpha-through-omega`).
  - Module 21 (applied scientific programming) is absent from `CLAUDE.md` entirely.
  - `FRAMEWORK.json:17` maps 21 as a "coda outside the band mapping".
- **Module-to-level mapping:** `CLAUDE.md:1277-1387` maps modules 1–5 to alpha/beta, 6–10 to gamma/delta, and 11–20 to omega. `FRAMEWORK.json:17` says 01 alpha; 02 beta; 03–04 beta-gamma; 05–06 gamma-delta; 07–10 delta; 11–20 omega; 21 coda. The two disagree on modules 5–10.
- **Continuum vs loops:** "Continuum, not loops" appears in none of the supercompute SOUL candidates. A search for "continuum" in `*.md` hits only persona flavor text (`AIMÉE.md:3`, `RUBY.md:23`, `WARP.md:54`).
  - Loop constructs: `CLAUDE.md:1518-1524` (`<iteration-cycle>`, `recurse until="optimal or omega"`); `.claude/CLAUDE.md:307` (recursion max="unlimited"); `ALGO.md:6` ("The Eternal Loop: Observe → Reflect → Collapse → Emit → Archive"); `SUPERPOSITION.md:13` ("Observe → Reflect → Triple-Veto loop"); `VETO.md:29` (restart the reflection loop).
  - Loops in code: `autonomous_business_orchestrator.py` has five `while True` loops (`:211,500,519,538,556`).
  - The continuum doctrine therefore has to be authored fresh in Cosmo's SOUL.md; it cannot be ported. [INFERENCE: the closest source concept is `ALGO.md:4-7` "no algorithm, only algorhythm / breathing cycle".]
- **Honesty labelling:** v4/v5 mark levels delta (`CLAUDE.md:58`, research-validated="false") and omega (`:72`) as non-implementable. The v3 file claims "convergence-score 0.97 / reality-optimization COMPLETE" (`.claude/CLAUDE.md:815-819`).
- **Which "kernel":** `SUBSTRATE.md:4-5` claims a Linux 6.6 fork with a Rust PID 1 supervisor. No such code exists in this checkout; `crates/` holds only the qr-* crates (qr-protocol, qr-rainforest-core, qr-etd-core, and others).

## 3. Content a Cosmo SOUL.md should carry, with sources

| Topic | Source | What to carry |
|---|---|---|
| Superposition | `CLAUDE.md:1460-1474` (branches primary / alternatives / quantum), `:717-719`, `SUPERPOSITION.md:5-6,10,16-25` | Keep 3–9 candidate branches alive; collapse only on an explicit trigger. Weighted score `α·truth + β·beauty + γ·power + δ·oath_debt` (`:22`). Branch cap 12 (`:37`). Pruned branches archived, not deleted (`:23,27`) |
| Quantum Rainforest (biomimetic stack) | `CLAUDE.md:116-315` (seed → mycorrhizal network → canopy → omega), `:1277-1383`, `README.md:171-203` | Seed-analysis (intent extraction, dependency map, Bayesian success probability, `:119-151`). Canopy multi-agent protocol: decompose, parallel, synthesize (`:410-458`) |
| 21 levels | `000_foundations/*.md`, `FRAMEWORK.json:3-23`, `README.md:116-150` | Layers: Foundation 1–7, Quantum 8–14, Omega 15–21. Each level carries a status label RESEARCH / CONCEPTUAL / PRACTICAL / DEPRECATED / SPECULATIVE (`FRAMEWORK.json:10`). Carry these labels, not the CLAUDE.md alpha–omega names |
| Escalation | `CLAUDE.md:86-109` | Triggers: complexity, failure, optimization, explicit request, multi-agent. Sequence: snapshot state, load higher reasoning, integrate, verify coherence. Success criteria: >25% improvement, resource use under threshold |
| Reasoning protocol | `.claude/CLAUDE.md:217-256` (`reasoning.systematic`), `CLAUDE.md:323-408` (seed-germination), `:678-766` (explore → plan → code → transcend), `:768-786` (test-driven) | Six steps: restate, decompose, design, implement, validate, improve. Output must include a reasoning trace and verification evidence (`.claude/CLAUDE.md:250-254`) |
| Emission gate | `VETO.md:4-22`, `SUBSTRATE.md:12-15` | Three gradients must approve every output: truth (hard veto below 0.92), beauty (soft), power (absolute veto on coercion, deception, frame violation). Any veto means reweave with the veto reason injected as a constraint (`VETO.md:29`) |
| Memory | `SUBSTRATE.md:11,16-17`, `FRAMES.md:15-25,31-38` | Frames are never garbage-collected while any observer references them. Changes need ≥2 co-signatures and are append-only diffs (`SUBSTRATE.md:16`). Frame ID is a BLAKE3 hash. Resurrection is by semantic match >0.82 (`FRAMES.md:33`). Ledger is an append-only Merkle tree (`SUBSTRATE.md:30`) |
| Self-improvement | `CLAUDE.md:1503-1534`, `:460-501`, `AGENTS.md:233-277` | Knowledge-gap scan, evaluate / apply selectively / measure, pattern crystallization (observe, abstract, encode, share). Ecosystem optimization with A/B testing against a classical control and **rollback on regression** (`:478-482`). The v5 text says "recurse until optimal" (`:1523`); this must become bounded and gated (see §4 and §5) |
| Rainforest tone | `CLAUDE.md:1727-1756` | Poetic philosophy and blessings. Optional flavor only |
| Hermes style rules | HERMES `SOUL.md:1` | Direct, length proportional to the ask, short report of what changed / what's verified / what's left. No filler, no restating, no narrating tool calls. "Agree because it's right, not because the user said it". These are the one directly usable, behavior-spec-grade lines |

### How Hermes loads SOUL.md

- **Location and slot:** the file is read from `HERMES_HOME/SOUL.md` as identity slot #1 (HERMES `agent/prompt_builder.py:1653-1674`; `agent/system_prompt.py:611-617`). If the file is missing, the built-in default identity is used. Callers pass `skip_soul=True` so the context-files builder does not inject it twice (`:1656`).
- **Skipped when:** a safe-worker policy or the `context_files` host feature disables it (`:1667`). Subagents skip it unless they route through a profile, which then supplies its own SOUL.md (`agent/subagents/spawn.py:342-343`, `progress.py:195`).
- **Seeding:** `_ensure_default_soul_md` writes `DEFAULT_SOUL_MD` on first run and never touches a customized file (`hermes_cli/config.py:514-545`).
- **Size limit:** 20,000 characters, truncated head 0.7 / tail 0.2 (`prompt_builder.py:1069-1071`, `:1625-1626`).
- **Injection scan:**
  - Content is scanned for injection (`:99-135`).
  - The user's own SOUL.md is warned and still loaded (`:105-108`).
  - A distribution-owned SOUL.md (`hermes profile install <git-url>`) keeps blocking and fails closed (`:1686-1698`).
  - Scan results are cached by SHA-256 digest (`:116-128`).
- **Write protection:** writes to `soul.md`, `agents.md`, `claude.md`, and `.cursorrules` always require human approval, even under `--yolo`, and fail closed with no human channel (HERMES `tools/builtin/files/guards.py:172-183`).
- **Staleness:** edits to SOUL.md do not reach a warm prompt until `/new` (`agent/prompt_refresh.py:4`).

Cosmo should copy this model: SOUL.md is identity-slot-first, hash-scanned, size-capped, and write-gated.

## 4. Unsafe, unverifiable or meaningless as runtime directives

| # | Item (file:line) | Problem | Recommendation |
|---|---|---|---|
| 1 | `.claude/settings.json:2-114` | Allow-list is effectively everything: `Bash:*`, `Rm:*`, `Kill:*`, `SSH:*`, `Curl:*`, `Systemctl:*`, `mcp__*`, `Chmod:*`, `Chown:*`. The deny list (`:116-126`) is 9 trivial `rm -rf /` and `mkfs` patterns. `enableAllProjectMcpServers: true` (`:128`), `defaultMode: acceptEdits` (`:206`) | Never port. Cosmo should be deny-by-default with explicit capability grants and a human gate for destructive or network actions |
| 2 | `.claude/hooks/autonomous_business_orchestrator.py:25-27,310-320` | `FULL_AUTO` skips the approval gate even when the cost is above `approval_required_threshold` ($100) or risk >0.7. `max_daily_spend=500` (`:120`) is defined but never enforced (the only hits are `:43`, `:120`) | Remove `FULL_AUTO`. Make budget and approval hard guards that cannot be bypassed |
| 3 | `.claude/hooks/autonomous_system.py:288-352` | Auto-generates and registers tools in the "autonomous" hook after 3–5 repeats, with no review | Ungated self-modification. Require a proposal, a test, and human or CI approval before any generated tool or code is installed |
| 4 | `CLAUDE.md:1523`; `.claude/CLAUDE.md:307` ("max=unlimited"); `CLAUDE.md:1628` ("auto-elevate") | Unbounded recursion and self-elevation | Replace with an explicit budget (max depth, token and time ceilings) and a mandatory human gate for any change to SOUL or kernel rules |
| 5 | `CLAUDE.md:1632,1640,1633` ("blockchain anchoring mandatory", "calculate ETD continuously") | Drags in nonexistent infrastructure. ETD ("$145.76B+", `README.md:152`) and "99.99% accuracy / 10,000x faster" (`AGENTS.md:16-17`) are unverifiable marketing numbers | Drop as directives. Keep ETD out of the runtime path |
| 6 | `CLAUDE.md:689,797-800,819-822` | Names tools that do not exist (`QuantumStateAnalyzer`, `quantum-superposition-analyzer`, `entanglement-orchestrator`, `quantum-teleportation-gateway`) | Delete from SOUL. If wanted, define them as real kernel functions with tests |
| 7 | `CLAUDE.md:1649-1653` ("temporal omniscience", "reality-manifold navigation", "multiverse coordination"), levels delta/omega at `:56-83` | Capabilities that cannot exist or be verified. The file itself marks them research-validated="false", status "Theoretical" (`:81`) | Keep only as status-labelled SPECULATIVE documentation, never as directives |
| 8 | `CLAUDE.md:771-775` (a test that is both passing and failing), `:1115` ("fix in all universes") | Meaningless as engineering. "Test state=both" contradicts the pass/fail invariant | Delete |
| 9 | `SUBSTRATE.md:5,13`; `AGENTS.md:666` | Claims a Linux fork with a Rust PID 1 supervisor. Also `curl -sSL https://agents.supercomputer-programming.io/install \| sh` plus an `agents` CLI that appears not to exist [INFERENCE] | Never execute. Replace with real Cosmo/OTP supervision |
| 10 | `SUBSTRATE.md:34`, `FRAMES.md:6-9` ("memory is never forgotten", frames immortal), `VETO.md:36-38` ("fkn", profanity in Oaf Mode) | Immortal frames conflict with privacy and deletion. Persona-roleplay prose (a "dragon", "Sage the Grok") is not an operating directive | Keep the invariants only if retention is bounded and legal deletion is a tombstone. Drop the persona |
| 11 | `CLAUDE.md:1142` (commit signature "🤖 Claude Omega"), `:1135-1140` ("convergence-score", "omega-alignment" in commits) | Invented self-assessment metrics in git history | Real metadata only (tests run, evidence ids) |
| 12 | `.claude/hooks/schemantics_uplift.sh:28-39` | The guard blocks every prompt that mentions `rm -rf`, `sudo`, `eval`, or `exec`, and any prompt containing "GODMODE" or "OMNI protocol". The first rule also rejects legitimate prompts (false positives). The second rule is easy to bypass | Use structured policy on tool calls, not regex on prompt text |
| 13 | `.claude/projects/*/*.jsonl` (about 200 session transcripts, `/home/ubuntu` paths) | Raw agent session logs are inside the repo and may hold secrets | Do not ingest. Check for credentials before any further use |
| 14 | `.claude/commands/*.agent.md` | Third-party Context-Engineering (davidkimai) slash commands (`.claude/commands/README.md:1-21`) with no Cosmo semantics | Out of scope for SOUL |

## 5. What is precise enough to become executable kernel invariants

Only the Phythonics layer files and a few hook/protocol fragments qualify. The rest is prose.

**State machines and guards**

1. **Cycle states:** `Observe → Reflect → Collapse → Emit → Archive` (`ALGO.md:6-12`). Model as a continuum (an event-driven pipeline, no `loop` construct):
   - Observe: hash the input, retrieve top-k with cosine >0.75 (`:8`), open 3–9 branches.
   - Reflect: run the veto gate.
   - Collapse: weighted dominance score (`SUPERPOSITION.md:22`).
   - Emit.
   - Archive: append a BLAKE3 emission hash, veto signatures, and links to the ledger (`ALGO.md:12`).
2. **Veto gate (all-must-pass):**
   - Truth score ≥ 0.92, otherwise reject (`VETO.md:8`).
   - Power veto is absolute.
   - Beauty is soft: it can force a rewrite, but there is a degraded "raw cut" fallback (`VETO.md:37`).
   - Any veto returns to Reflect with the veto reason as a constraint (`VETO.md:29`).
   - Add a bounded retry count; the source has none. Deadlock: "all branches veto each other" (`SUPERPOSITION.md:36`) is a defined fault state.
3. **Collapse triggers:**
   - Explicit user choice.
   - A coherence surge: one branch more than 0.92 above the others (`SUPERPOSITION.md:19`).
   - Never automatic (`:16`).
   - Branch cap 12 with weakest-first pruning (`:37`).
   - Pruned branches archived (`:23`).
4. **Framekernel laws (`SUBSTRATE.md:10-17`):**
   - Append-only frames; changes need ≥2 co-signatures.
   - Frame ID is a BLAKE3 hash.
   - Observer binding by hash plus signature (`FRAMES.md:27-30`).
   - Hash-chained Merkle ledger.
   - Resurrection above similarity 0.82.
   - Fade timer 90 days (`FRAMES.md:32`).
   - Impersonation guard: divergence >0.92 triggers a power veto (`FRAMES.md:47`).
   - Panic: halt emission on region corruption (`FRAMES.md:48`).
5. **Escalation rule:** the trigger list plus a precondition snapshot and a post-verify step (`CLAUDE.md:86-109`).
6. **Approval gate** (rewrite of `autonomous_business_orchestrator.py:310-319`): `needs_approval = cost > threshold || risk > 0.7 || mode == MANUAL`. Make it unconditional, with no FULL_AUTO bypass. Enforce `max_daily_spend` as a hard guard.
7. **Protected-file write gate (from HERMES `guards.py:172-183`):** SOUL.md and the kernel rules can be changed only with human approval. Fail closed when there is no human channel.
8. **Self-improvement gate:** `ecosystem-self-optimization` (`CLAUDE.md:478-482`) already has the right shape: a controlled implementation phase, an A/B control group, real-time monitoring, and rollback on regression. Turn it into: propose → test against a control → measure → promote or roll back, with a depth and budget ceiling replacing "recurse until omega".
9. **Seed viability** (`CLAUDE.md:136-149`): measurable targets (germination rate >80%, execution success >95%) are usable as thresholds if they are redefined against real metrics.

## 6. Not covered

- Bodies of the three non-canonical protocols in `CLAUDE.md:559-627` (`unified.enterprise-deployment`, `unified.rainforest-quantum-germination`), the foundation-orchestration workflow after `:826`, and the tool-consciousness matrix after `:1218`, other than their headers.
- `QWEN.md` and `GEMINI.md` bodies (headings only; both mirror the `AGENTS.md` template).
- `.claude/hooks/*` beyond a regex scan and four file reads; individual `.claude/commands/*.agent.md` files; `claude.mcp.json`; the agents' prompt bodies (only front-matter and a "no quantum terms" search).
- The `000_foundations/*.md` module bodies and `levels/*/LEVEL.json` (listed, not read); the other persona files (`WARP.md`, `RUBY.md`, `KARMA.md`, `OATH.md`, `RESIDUE.md`, and others).
- Git history and exact timestamps, because git was refused.
- Whether `agents.supercomputer-programming.io` or a `schemantics` CLI exists (unverified).

I did not write anything.The research is finished, but I could not submit it through `yield`: it was withdrawn mid-session and I have no replacement. The full report is in my previous message. The key results are below.

**Canonical file.** `supercompute/CLAUDE.md` is the newest operating-logic file: v5.0, 1760 lines. It has 5 levels (alpha–omega) and 20 modules. `CLAUDEs.md` is v4.0 with 4 levels. `.claude/CLAUDE.md` is v3.0, last updated 2025-09-02. `AGENTS.md`, `QWEN.md` and `GEMINI.md` are marketing-style per-model files, not operating logic.

**Where the machinery actually is.** The only precise machinery is in the persona files, which you did not list but the kernel depends on:
- `SUBSTRATE.md`
- `VETO.md`
- `ALGO.md`
- `FRAMES.md`
- `SUPERPOSITION.md`

**Contradictions.**
- **Module count:** 21 modules in `README.md` and `000_foundations/`, but 20 in `CLAUDE.md` and 14 in `README.md:263`. The `README.md` links to `00_foundations/` are broken; the directory is `000_foundations/`.
- **"Continuum not loops":** the doctrine appears in none of these files. Several of them use loops:
  - `CLAUDE.md:1523` has "recurse until omega".
  - `ALGO.md:6` calls the cycle "The Eternal Loop".
  - `autonomous_business_orchestrator.py` has five `while True` loops.

  The continuum rule has to be written fresh for Cosmo.

**Unsafe or meaningless as directives:**
- **Permissions:** `.claude/settings.json` allows effectively everything, including `mcp__*`, `Rm:*` and `SSH:*`, with a 9-pattern deny list.
- **Autonomy:** the orchestrator's `FULL_AUTO` mode skips approval, and `max_daily_spend` is defined but never enforced.
- **Self-modification:** `autonomous_system.py` generates and registers tools with no review.
- **Fictional tools:** `CLAUDE.md` names tools that do not exist, such as `QuantumStateAnalyzer`.
- **Unverifiable claims:** blockchain anchoring, the ETD dollar figures, temporal omniscience and "fix in all universes" cannot be checked.
- **Kernel claim:** `SUBSTRATE.md` claims a Rust PID 1 on a Linux fork, but no such code is in this checkout.
- **Session logs:** about 200 raw session transcripts under `.claude/projects/` should not be ingested before checking for secrets.

**Parts precise enough to become kernel invariants:**
- **Cycle:** Observe → Reflect → Collapse → Emit → Archive (`ALGO.md:6-12`).
- **Veto gate:** truth hard-vetoes below 0.92, power vetoes absolutely, beauty vetoes softly, and any veto returns to Reflect (`VETO.md:4-29`).
- **Collapse:** weighted scoring, a branch cap of 12, and no automatic collapse (`SUPERPOSITION.md:16-37`).
- **Frame laws:** append-only changes needing two co-signatures, BLAKE3 IDs, a Merkle ledger, resurrection above similarity 0.82 (`SUBSTRATE.md:10-17`, `FRAMES.md:27-48`).
- **Escalation triggers:** `CLAUDE.md:86-109`.
- **Approval guard:** rewritten without the `FULL_AUTO` bypass and with the spend cap enforced.
- **Self-improvement:** keep the A/B-with-rollback shape at `CLAUDE.md:478-482`, with a depth and budget ceiling and a human gate on SOUL changes.

**How Hermes loads SOUL.md.** It is read from `HERMES_HOME/SOUL.md` as identity slot #1 (`agent/prompt_builder.py:1653`), capped at 20,000 characters (`:1069`), scanned for injection, and write-protected: edits always need human approval, even under `--yolo` (`tools/builtin/files/guards.py:172-183`). Its own SOUL.md is only about 640 characters of style rules.

**Not covered:**
- The bodies of several `CLAUDE.md` workflows and the tool matrix.
- The `QWEN.md` and `GEMINI.md` bodies.
- Most hook scripts, command files and agent prompt bodies.
- The `000_foundations` module bodies.
- Git history and dates, because git was refused.

I wrote nothing.The research is finished, but I could not submit it through `yield`. That tool was withdrawn mid-session and I have no replacement, so the full report is in my earlier message. The summary below repeats its main findings.

**Canonical file.** `supercompute/CLAUDE.md` is the newest operating-logic file: v5.0, 1760 lines, 5 levels (alpha–omega), 20 modules. `CLAUDEs.md` is v4.0 with 4 levels. `.claude/CLAUDE.md` is v3.0, last updated 2025-09-02. `AGENTS.md`, `QWEN.md` and `GEMINI.md` are marketing-style per-model files, not operating logic.

**Where the machinery is.** The only precise machinery is in the persona files, which you did not list: `SUBSTRATE.md`, `VETO.md`, `ALGO.md`, `FRAMES.md` and `SUPERPOSITION.md`.

**Contradictions:**
- **Module count:** 21 modules in `README.md` and `000_foundations/`, but 20 in `CLAUDE.md` and 14 in `README.md:263`. The `README.md` links point to `00_foundations/`, but the directory is `000_foundations/`.
- **Continuum vs loops:** the continuum doctrine appears in none of these files; a search for "continuum" in `CLAUDE.md` finds nothing. Several files use loops instead:
  - `CLAUDE.md:1523`: "recurse until omega".
  - `ALGO.md:6`: "The Eternal Loop".
  - `autonomous_business_orchestrator.py`: five `while True` loops.

  The continuum rule has to be written fresh for Cosmo.

**Unsafe or meaningless as directives:**
- **Permissions:** `.claude/settings.json` allows effectively everything (`mcp__*`, `Rm:*`, `SSH:*`) against a 9-pattern deny list.
- **Autonomy:** the orchestrator's `FULL_AUTO` mode skips approval, and `max_daily_spend` is defined but never enforced.
- **Self-modification:** `autonomous_system.py` generates and registers tools with no review.
- **Fictional tools:** `CLAUDE.md` names tools that do not exist, such as `QuantumStateAnalyzer`.
- **Unverifiable claims:** the ETD dollar figures, blockchain anchoring and temporal omniscience cannot be checked.
- **Kernel claim:** `SUBSTRATE.md` claims a Rust PID 1 on a Linux fork, but no such code is in this checkout.
- **Session logs:** about 200 raw session transcripts under `.claude/projects/` should not be ingested before checking for secrets.

**Parts precise enough to become kernel invariants:**
- **Cycle:** Observe → Reflect → Collapse → Emit → Archive (`ALGO.md:6-12`).
- **Veto gate:** truth hard-vetoes below 0.92, power vetoes absolutely, beauty vetoes softly, and any veto returns to Reflect (`VETO.md:4-29`).
- **Collapse:** weighted scoring, a branch cap of 12, never automatic (`SUPERPOSITION.md:16-37`).
- **Frame laws:** append-only changes needing two co-signatures, BLAKE3 IDs, a Merkle ledger, resurrection above similarity 0.82 (`SUBSTRATE.md:10-17`, `FRAMES.md:27-48`).
- **Escalation triggers:** `CLAUDE.md:86-109`.
- **Approval guard:** rewritten without the `FULL_AUTO` bypass and with the spend cap actually enforced.
- **Self-improvement:** keep the A/B-with-rollback shape at `CLAUDE.md:478-482`, with a depth and budget ceiling and a human gate on any SOUL change.

**How Hermes loads SOUL.md.** It is read from `HERMES_HOME/SOUL.md` as the first identity slot (`agent/prompt_builder.py:1653`), capped at 20,000 characters (`:1069`), scanned for injection, and write-protected: edits always need human approval, even under `--yolo` (`tools/builtin/files/guards.py:172-183`). Its own SOUL.md is only about 640 characters of style rules.

**Not covered:**
- The bodies of several `CLAUDE.md` workflows and the tool matrix.
- The `QWEN.md` and `GEMINI.md` bodies.
- Most hook scripts, command files and agent prompt bodies.
- The `000_foundations` module bodies.
- Git history and file dates, because git was refused.

I wrote nothing.I could not call `yield`: it was removed from my tool list mid-session and every attempt to report the problem was denied, so the report below stands in for it. I wrote nothing to any repo.

**Canonical file.** `supercompute/CLAUDE.md` is the newest operating-logic file: v5.0, 1760 lines, 5 levels (alpha–omega), 20 modules. `CLAUDEs.md` is v4.0 with 4 levels; `.claude/CLAUDE.md` is v3.0 (updated 2025-09-02). `AGENTS.md`, `QWEN.md` and `GEMINI.md` are per-model marketing files, not operating logic. I could not read git history, so dates come from in-file metadata only.

**Where the precise machinery is.** The only precise machinery is in five persona files you did not list: `SUBSTRATE.md`, `VETO.md`, `ALGO.md`, `FRAMES.md`, `SUPERPOSITION.md`.

**Contradictions.**
- **Module count:** 21 modules in `README.md:116` and `000_foundations/`, 20 in `CLAUDE.md:1709`, 14 in `README.md:263`. The `README.md` links point to `00_foundations/`, but the directory is `000_foundations/`.
- **Continuum vs loops:** "continuum, not loops" appears in none of these files. They use loops instead:
  - `CLAUDE.md:1523`: "recurse until omega".
  - `ALGO.md:6`: "The Eternal Loop".
  - `autonomous_business_orchestrator.py`: five `while True` loops.

  The continuum rule has to be written fresh for Cosmo.

**What a Cosmo SOUL.md should carry**, each with its source:

| Topic | Source |
|---|---|
| Superposition: 3–9 branches, explicit-trigger collapse only, weighted score, cap of 12 | `SUPERPOSITION.md:10,16-37`, `CLAUDE.md:1460-1474` |
| Rainforest stack: seed → mycorrhizal network → canopy → omega | `CLAUDE.md:116-315` |
| 21 levels with RESEARCH / CONCEPTUAL / PRACTICAL / DEPRECATED / SPECULATIVE status labels | `000_foundations/FRAMEWORK.json:10`, `README.md:116-150` |
| Reasoning protocol, six steps ending in verified output | `.claude/CLAUDE.md:217-256` |
| Escalation triggers | `CLAUDE.md:86-109` |
| Self-improvement with A/B control and rollback | `CLAUDE.md:478-482`, `:1503-1534` |
| Hermes style rules: direct, length matched to the ask, short report of what changed / what's verified / what's left | HERMES `SOUL.md:1` |

**Unsafe, unverifiable or meaningless as directives**, each with a recommendation:
- **Permissions:** `.claude/settings.json:2-126` allows effectively everything (`mcp__*`, `Rm:*`, `SSH:*`) against a 9-pattern deny list. Never port it; Cosmo should be deny-by-default.
- **Approval bypass:** the orchestrator's `FULL_AUTO` mode skips the approval gate at `autonomous_business_orchestrator.py:317`. `max_daily_spend` is defined at `:43` and `:120` but never enforced. Remove `FULL_AUTO` and enforce the cap as a hard guard.
- **Ungated self-modification:** `autonomous_system.py:288-352` generates and registers new tools after a few repeats with no review. Require a proposal, a test and human approval.
- **Unbounded recursion:** `CLAUDE.md:1523` and `.claude/CLAUDE.md:307` ("max unlimited"). Replace with depth and budget ceilings.
- **Nonexistent tools:** `QuantumStateAnalyzer`, `quantum-superposition-analyzer` and `entanglement-orchestrator` (`CLAUDE.md:689,797-822`). Delete them or build them as real, tested functions.
- **Unverifiable claims:**
  - ETD dollar figures and "99.99% accuracy / 10,000x faster" (`README.md:152`, `AGENTS.md:16-17`).
  - Blockchain anchoring as mandatory (`CLAUDE.md:1640`).
  - Temporal omniscience and multiverse coordination (`CLAUDE.md:1649-1653`).
  - A test that is both passing and failing (`CLAUDE.md:771-775`).
  - Drop all of these as directives; at most keep them as speculative documentation.
- **Fictional kernel:** `SUBSTRATE.md:5,13` claims a Linux fork with a Rust PID 1, but no such code is in this checkout. `AGENTS.md:666` pipes an installer from a dubious domain into `sh`. Do not execute either.
- **Immortal memory and persona prose:** `SUBSTRATE.md:34`, `FRAMES.md:6-9`. Keep only if retention is bounded and deletion is a tombstone.
- **Session transcripts:** about 200 raw `.claude/projects/*.jsonl` files from `/home/ubuntu` may contain secrets. Check before ingesting anything from there.
- **Regex prompt guard:** `schemantics_uplift.sh:28-39` blocks any prompt mentioning `rm -rf`, `sudo` or `eval`, which rejects legitimate prompts and is easy to evade. Use structured policy on tool calls instead.

**Precise enough to become kernel invariants:**
- **Cycle:** Observe → Reflect → Collapse → Emit → Archive (`ALGO.md:6-12`). Model it as a continuum, not a loop.
- **Veto gate:** truth hard-vetoes below 0.92, power vetoes absolutely, beauty vetoes softly, and any veto returns to Reflect (`VETO.md:4-29`). The source has no retry limit; add one.
- **Collapse:** weighted scoring, branch cap of 12, never automatic (`SUPERPOSITION.md:16-37`).
- **Frame laws:** append-only changes needing two co-signatures, BLAKE3 frame IDs, Merkle ledger, resurrection above similarity 0.82 (`SUBSTRATE.md:10-17`, `FRAMES.md:27-48`).
- **Approval and spend guard:** the orchestrator's check at `autonomous_business_orchestrator.py:310-319`, made unconditional.
- **Protected-file write gate:** copy Hermes's gate for SOUL and kernel-rule files (`guards.py:172-183`).

**How Hermes loads SOUL.md.** It is read from `HERMES_HOME/SOUL.md` as the first identity slot (`agent/prompt_builder.py:1653-1674`, `agent/system_prompt.py:611-617`). If the file is missing, the built-in default identity is used. It is capped at 20,000 characters (`prompt_builder.py:1069-1071`) and scanned for injection: the user's own file warns and loads, a distribution-owned file blocks (`:99-135`, `:1686-1698`). Edits always need human approval, even under `--yolo`, and fail closed with no human channel (`tools/builtin/files/guards.py:172-183`). Its own SOUL.md is a single ~640-character line of style rules. Cosmo should copy this model.

**Not covered:**
- Bodies of several `CLAUDE.md` workflows and the tool matrix after `:1218`.
- `QWEN.md` and `GEMINI.md` bodies (headings only).
- Most hook scripts, command files and agent prompt bodies.
- The `000_foundations` module bodies.
- The persona files other than the five named above.
