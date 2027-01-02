# Roadmap: Omega Prime

## Milestones

- ✅ **v1 One Omega Prime agent** — Phases 1-12 (shipped 2026-10-03)
- ✅ **v2 Enterprise hardening** — Phases 13-16 (shipped 2026-10-03)
- ✅ **v3 Grok Bot** — Phases 17-20 (shipped 2026-10-03)
- ✅ **v4 Third-party integrations** — Phases 21-25 (shipped 2026-10-03)
- ✅ **v5 Desk packs** — Phases 26-33 (shipped 2026-10-03)
- ✅ **v6 Grok ship** — Phases 34-38 (shipped 2026-10-03)
- ✅ **v7 Substrate surface** — Phases 39-43 (shipped 2026-10-03)
- ✅ **v8 Public launch** — Phases 44-45 (shipped 2026-10-03)
- ✅ **v9 SOTA upgrade** — Phases 46-52 (shipped 2026-10-08)
- ✅ **v10 Prime merge** — Phases 53-61 (shipped 2026-10-09; audit passed)
- ✅ **v11 Grok Bot native** — Phases 62-63 (shipped 2026-10-09; audit passed)
- ✅ **v12 Programming Desk merge** — Phases 64-67 (shipped 2026-10-09; audit passed)
- ✅ **v13 Grok Bot specialisation** — Phases 68-70 (shipped 2026-10-09; audit passed)
- ✅ **v14 Boundary alignment** — Phases 71-74 (shipped 2026-10-10; audit passed)
- ✅ **v15 Integrated Readiness and Repository Delivery** — Phases 75–78 (shipped 2026-10-12; audit 21/22, GROK-03 live import UAT deferred by the user)
- ✅ **v16 Enterprise Hardening and Continuous Verification** — Phases 79–84 (shipped 2026-10-13; audit PASS 13/13, sidecar ships BLOCKED pending signed RoE)
- ✅ **v17 XML Prompt Standard** — Phases 85–88 (shipped 2026-10-14; every first-party prompt wrapped in XML tags like Programming Desk, enforced by a gate)
- ✅ **v18 Operator posture** - Phases 89-95 (shipped 2026-10-14). Seven upgrades accepted when the operator said to continue.
- ✅ **v19 Installer bindings** - Phase 96 (shipped 2026-10-15). A fresh install binds its own Linear and Notion, treats the existing gateways as optional, and fails setup when `prime-agent` is empty. *(Revised by the three-agent port, Wave 4: the empty-`prime-agent` setup failure is retired — absence is now the expected post-port state; see MILESTONES.md v19 revision note. Wave 7 completed the deletion: both gitlinks, the kernel code and the `prime_*`/`rlm_*` roster families are gone.)*
- **v20 Wiring** — Phases 97–103 (in progress 2026-10-21). Staged from the 2026-10-21 read-only wiring audit (`/workspace/omes-bot-wiring-audit/AUDIT.md`): explicit substrate configuration with a safe settings loader, streamable-HTTP/SSE transport and argument/lease/memory contracts, shared memory, solo mode, engine wiring with no time caps, a real local executor, schedulers and dead modules, and Ultrathink integration. Phase 98 implementation was executed on its phase-specific branch; phase 97 remains authoritative for transport, endpoint resolution, source-aware search failures, and integration order.
- **v21 Sandbox wiring (task 00030)** — Phase 110+ (in progress 2026-10-21). Finish the omp-sandbox sbx-2 merge follow-ups (tsc clean, all still-applying Greptile #55 comments fixed with regression tests) before sbx-3 engine-backend work starts. Source contract: `/sandbox/home/refs/uplift2.xml` (node n2) and `/sandbox/home/refs/PR55-greptile-comments.md`.

Phase 98 requirements MEM-98-01..MEM-98-10 and four executable plans are in `.planning/phases/98-shared-memory-substrate-hindsight/`. Branch execution and verification are recorded in that phase directory's `SUMMARY.md`.

Phase 99 (solo mode, Desk optional) is implemented on its own branch and integrated onto main after Phases 97 and 98; see `.planning/phases/99-solo-mode-desk-optional/`.

Phase 100 (omp engine wiring) is complete and integrated after Phase 99 (PR #50); see `.planning/phases/100-omp-engine-wiring/`.

Phase 102 (Schedulers, dead modules, env docs) is integrated in wiring order (PR #52); see `.planning/phases/` for its summary.
- **v21 Event Stream** — Phases 104–108 (started 2026-10-23, task 00046). Apache Pulsar event backbone for the Autonomous Event-Driven ADLC; timer routines banned (event-driven only). Runs in parallel with v20; see `phases/104-event-stream-broker-decision-and-railway-spec/DESIGN.md`.
- **v22 Agent Tasks Harness wave-phases** — Phases 123–202 (recorded 2026-12-18). The literal wave-phases of the Agent Tasks Harness programme (Agent Tasks Space task 14: Waves 1–75 plus Wave 222, and the four owner-named gaps from the original SOTA commission) written into `.planning/phases/` so the programme is trackable from the repo. At recording: 74 of 76 legacy waves landed; Waves 74–75 at gate.
- **Cosmo True Form — COMPLETE (2026-12-24)** — full-depth Cosmo-native rename of the host: modules `CosmoHost`/`CosmoHostWeb`, NIF `cosmo_native`, OTP app `:cosmo_host`, directory `cosmo_host/`. W1 census + rename map; W2 rename PRs #221/#223/#224/#225/#226 landed (production relaunched from `cosmo_host/`); W3 documentation (PR #227, eleven system docs); W4 branded visuals (PR #228, nine rendered assets); W5 motion documentation (PR #229, two Blender/EEVEE videos); W6 verification (PR #230; production relaunched from final tree `6ccf56e9`, /health 200 app=cosmo_host); WZ close-out (remainders register R-TF-1..R-TF-7, Plane materialisation, housekeeping). Record: `.planning/phases/cosmo-true-form/` (SUMMARY.md + REMAINDERS.md).
- **v23 Cosmo host** — Phases 204–211 (2026-12-24). Hardening, quality gates, Quantum Rainforest, Rattle kernel, agent engine, eternal improvement, data mesh and console T1; audit in `milestones/v23-MILESTONE-AUDIT.md`.
- **Cosmo Trading Component — W6 IN PROGRESS (2026-12-25)** — paper-first trading component inside Cosmo + learning-continuum examination; W0–W5 landed (W4 via PR #255 at 414292e3; W5 via PR #258 at a0c47fbe — both under owner-ruled score-skips on fully green CI, no 5/5 claimed; W5 record: W5-RECEIPT.md addendum 4). W6 SOON witness lane (build plan §8 S1–S2) in progress. Five W5 minors carried to W7 by name: F-24, F-25, F-26/F-32, F-29, F-33. Record: `.planning/phases/cosmo-trading-component/`.
- **runners-upgrade W3 — Legible gate receipts — LANDED (2026-12-28)** — the unnamed-failure sanitisation lived in the host gate leg (400-byte output tail cut the failing test's name); the fix of record is cosmo-upgrade W3 PR #289 (CosmoHost.GateFailures: failures [{name, module, file, line}] + failure_count per leg, 8 MB parse window, no assertion text). Serving release e019796b2f9f already contained it (repo↔release diff-identical, no redeploy). Acceptance proven live through the connector helper: a deliberately reddened scaffold test (CosmoHost.W3ProofRedTest, never committed, deleted after the run) was NAMED in the qua_gates_run receipt (ok:false, failure_count 1); production ends green (943 mix + 13 cargo, ok:true). Record: `.planning/phases/runners-upgrade/03-PLAN.md` + `03-SUMMARY.md`.
- **runners-upgrade W2 — Cosmo host self-return — LANDED (2026-12-28)** — cosmo_host systemd supervision (installed by cosmo-upgrade W2, PR #288) verified against the wave brief: unit byte-identical repo↔/etc, enabled + WantedBy multi-user.target, env from /data/dev/env.sh with the 14-tool COSMO_CONNECTOR_ALLOW, health timer live. Kill-and-return acceptance passed live 2026-12-28 (SIGKILL 00:15:13Z → new MainPID serving HTTP 200 at 00:15:21Z). Leverage pass: qua_gates_run ok:true (943 mix + 13 cargo passed), durable_status + lead_roster_status answered post-restart. Boot persistence unit-verified, NOT reboot-tested. Record: `.planning/phases/runners-upgrade/`.

- **v24 Wanda base** — Phases 212–219 (shipped 2026-12-28; audit in `milestones/v24-MILESTONE-AUDIT.md`). Port Wanda's stronger base into Cosmo: verified policy core, durable crash-only sessions, edit safety, compaction, a Rust guest executor and per-session microVM guests. Requirements and owner decisions: `milestones/v24-REQUIREMENTS.md`.
- **v25 Verified calls** — Phases 220–223 (shipped 2026-12-28; audit in `milestones/v25-MILESTONE-AUDIT.md`). Byte-level verification of every tool call and skill load: two Rattle verifiers with proofs and their Rust twin.
- **v26 Open remainders** — Phases 224–230 (shipped 2026-12-29; #338–#341 merged, owner-gated items open; audit in `milestones/v26-MILESTONE-AUDIT.md`).
- **v27 Agent basics** — Phases 231–245 (merged 2026-12-30, deployed 2027-01-01 in release `219a507796b0`, alloc `2001f23c`). Session durability, unblocking and 50 verified agent basics; requirements in `milestones/v27-REQUIREMENTS.md`.
- **Latest project progress — 2027-01-02** — main `a15e04d1`; live release `a15e04d146cd` (job v35, alloc `4d3b613a`, image `913a38275799`, `/ready` 8/8) carries the post-release merges #502 (console auth/redaction restoration), #503 (console test split) and #506 (session-provider no-quarantine); session-provider host service updated to release `a15e04d146cd`. Console Space Path B publish for #502/#503 remains pending (Space source tree is on the Muse VM, unreachable from the host). The prior release `219a507796b0` carried v27's 50 verified agent-basics improvements (#440–#445), the 8 harness phases from the four-agent forensics (#471/#475/#482/#486/#488/#490/#491), and Cosmo-50 A-series (#492/#493/#496; register 40/51 landed — 29 L + 11 A, 2 partial, 5 superseded, 3 absent, 1 closed-unverifiable; W6 four-agent port absorbed with no duplicate build). `COSMO_ANCHOR=on` has 60 confirmed Solana devnet anchor windows through `2027-01-02T01:00Z`; legacy Databend 18000 rows merged into canonical 8000 and stopped. Deletions: reconciliation pass 1 #504 (45/46 Cosmo scratch clones, 176/198 workspace clones, 58/105 worktree markers; 70 refs preserved), pass 2 #505 (remaining 22 clones + 47 worktree markers; 28 new refs; 12 legitimate submodule markers kept; 3 fresh in-flight scratch clones untouched), pass 3 #507 (all 48 `.wt` snapshots + loose files + agent-realm-wt/_briefs; 27 refs under `refs/wt-reconciled/`; 158 sha256 checks); session-provider #506 deployed 2027-01-02 in release `a15e04d146cd`; console #502/#503 merged with Space Path B publish pending. Records: `milestones/v27-RECONCILIATION.md`.

- **v28 Cosmo Super Intelligence** — Phases 246–250 (planned 2027-01-02; in progress). Cosmo Super Intelligence lives inside Muse and Grok Bot through the Connectors and connects to the dedicated server (Nomad cluster + its own Kata Ubuntu VM for tool calls); the public website's chat uses Session Providers (Muse relay and Grok Bot, reached over Tailscale, with the Connector streaming tool calls and outputs into the chat) and Generative UI is to come from Thesis.dev's API with our own API key. Requirements and HITL defaults: `milestones/v28-REQUIREMENTS.md`, `milestones/v28-HITL.md`; phase plans under `phases/246-v28-*` … `phases/250-v28-*`; Plane programme `cosmo-v28`.

Archives: `milestones/v1-ROADMAP.md` through `milestones/v16-ROADMAP.md`
with phase directories under `milestones/v1-phases/` through
`milestones/v16-phases/`.

## Phases

### v28 Cosmo Super Intelligence (Phases 246–250) — planned 2027-01-02

Materialised 2027-01-02 from the owner's brief; HITL cards enqueued and answered
with their recommended defaults the same day (`milestones/v28-HITL.md`). Plane
programme `cosmo-v28` (parent issue with the code-blocked PRD and five phase
sub-issues). Requirements: `milestones/v28-REQUIREMENTS.md`.

- [ ] Phase 246: v28 Phase 1 / SI Wave 1 — Audit & baseline — wave 1 — CSI-01
- [ ] Phase 247: v28 Phase 2 / SI Wave 2 — Session Providers chat — wave 2, after 246 — CSI-02..CSI-05
- [ ] Phase 248: v28 Phase 3 / SI Wave 3 — Dedicated tool-call VM — wave 3, after 247 — CSI-06..CSI-08
- [ ] Phase 249: v28 Phase 4 / SI Wave 4 — Generative UI — wave 4, after 248 — CSI-09, CSI-10
- [ ] Phase 250: v28 Phase 5 / SI Wave 5 — Proof & closeout — wave 5, after 246–249 — CSI-11, CSI-12

### v27 Agent basics (Phases 231–245) — merged 2026-12-30, deployed 2027-01-01

All 50 are on `main` (PRs #440–#444), merged on local test results at the owner's instruction:
GitHub Actions is billing-locked, so no check ran. Deployed live 2027-01-01 in release `219a507796b0`
(alloc `2001f23c`, image `f5984dab`, `/ready` 8/8); the release also bakes the 8 harness phases and
the Cosmo-50 A-series (including #492 and #496). Audit: `milestones/v27-MILESTONE-AUDIT.md`.

- [x] Phase 231: Model dispatch reliability — wave A — AGB-01, AGB-02, AGB-03, AGB-15, AGB-16, AGB-35, AGB-36
- [x] Phase 232: Recovery and supervision — wave A — AGB-05, AGB-08, AGB-28
- [x] Phase 233: Service and sandbox hardening — wave A — AGB-09, AGB-10, AGB-17, AGB-18
- [x] Phase 234: Policy and workspace security — wave A — AGB-44, AGB-45
- [x] Phase 235: Durable board writes — wave A — AGB-49
- [x] Phase 236: Session lifecycle — wave B, after 231–235 — AGB-04, AGB-07, AGB-11, AGB-12, AGB-21, AGB-24, AGB-25, AGB-26, AGB-30
- [x] Phase 237: Operator control plane — wave B, after 231–235 — AGB-06, AGB-20, AGB-22, AGB-23
- [x] Phase 238: Tracker projection — wave B, after 231–235 — AGB-13
- [x] Phase 239: External processes — wave B, after 231–235 — AGB-43
- [x] Phase 240: Agent observability — wave B, after 231–235 — AGB-31, AGB-32, AGB-33
- [x] Phase 241: Model and context robustness — wave C, after 236–240 — AGB-19, AGB-37, AGB-39, AGB-40, AGB-41
- [x] Phase 242: Unblock from the tracker — wave C, after 236–240 — AGB-14, AGB-48
- [x] Phase 243: Background work durability — wave C, after 236–240 — AGB-42, AGB-47, AGB-50
- [x] Phase 244: Pause, drain, failover and redaction — wave D, after 241–243 — AGB-27, AGB-29, AGB-34, AGB-38, AGB-46
- [x] Phase 245: Close-out — after 231–244 — audit, Plane reconciliation, records

### v26 Open remainders (Phases 224–230) — code merged 2026-12-29, not deployed

- [x] Phase 224: Quantum Rainforest full spec — wave A — PR #338 (merged)
- [x] Phase 225: Agent-logic port — wave A — PR #341 (merged)
- [ ] Phase 226: Rust bulk-up — wave B, after 225 and 228 — PR #340 (merged); owner-gated: live mirror parity (BULK-02), release run (BULK-03)
- [x] Phase 227: SI Waves W4 code quality — wave A — #343
- [ ] Phase 228: v23/v24 audit open items — wave A — PR #339 (merged); owner-gated: 228.1, 228.3, 228.4
- [ ] Phase 229: Trading hardening record and paper run (owner-gated) — wave A — records only; owner-gated: P3, P4
- [ ] Phase 230: Close-out — wave C, after 224–229 — records and Plane reconciled (#343); owner-gated: release and production verification (230.2)

### v25 Verified calls (Phases 220–223) — shipped 2026-12-28

- [x] Phase 220: Verified evidence core and wire contract — wave A — #328
- [x] Phase 221: Tool-call verifier (Rattle + Rust) — wave B — #328
- [x] Phase 222: Skill-call verifier (Rattle + Rust) — wave B — #328
- [x] Phase 223: Verified host — wave C — #328

### v24 Wanda base (Phases 212–219) — shipped 2026-12-28

- [x] Phase 212: Verified core resync — plan mode and approvals (Rattle + Rust) — wave A — #296
- [x] Phase 213: Durable journal — Rust WAL codec, file backend, writer lease — wave A — #294
- [x] Phase 214: Guest executor protocol v1 in Rust — wave A — #295
- [x] Phase 215: Host approvals in Phoenix/OTP — wave B, after 212 — #319
- [x] Phase 216: Crash recovery, warden and durable-by-default sessions — wave B, after 213 — #319; live kill -9 check (216.4) passed
- [x] Phase 217: Edit safety from the journal and a port-isolated core — wave C, after 212 and 216 — #321
- [x] Phase 218: Context and compaction from Wanda phase 12 — wave C, after 216 — #321
- [x] Phase 219: A Nomad/Kata guest for each session — wave D, after 214 — #320

<details>
<summary>✅ v15 Integrated Readiness and Repository Delivery (Phases 75–78) — SHIPPED 2026-10-12</summary>

- [x] Phase 75: Integrated local readiness (11/11 plans) — completed 2026-10-10
- [x] Phase 76: Clean CI/CD (5/5 plans) — completed 2026-10-11
- [x] Phase 77: Maintained docs and knowledge base (7/7 plans) — completed 2026-10-12
- [ ] Phase 77.1: Grok Bot import packaging (INSERTED) (8/8 plans) — executed; live import UAT deferred by the user (`/gsd:verify-work 77.1`)
- [x] Phase 78: Repository marketing (2/2 plans) — completed 2026-10-12

</details>

<details>
<summary>✅ v16 Enterprise Hardening and Continuous Verification (Phases 79–84) — SHIPPED 2026-10-13</summary>

Seven evidence-grounded updates staged from the 2026-10-13 ultrathink run (Linear SPE-10591..10598, graph `ut-mv5xhkf8-8abb3c15`); full archive in `milestones/v16-ROADMAP.md` with phase directories under `milestones/v16-phases/`.

- [x] Phase 79: Purple-team sidecar hardening (3/3 plans) — completed 2026-10-13; sidecar ships BLOCKED pending signed RoE
- [x] Phase 80: Protected release pipeline (2/2 plans) — completed 2026-10-13; `grokbot-image-publish` environment live
- [x] Phase 81: Telemetry export and SLO alerting (2/2 plans) — completed 2026-10-13
- [x] Phase 82: Token rotation and usage quotas (2/2 plans) — completed 2026-10-13
- [x] Phase 83: Sandboxed execution verification (2/2 plans) — completed 2026-10-13
- [x] Phase 84: Live evals and regression tracking (1/1 plan) — completed 2026-10-13

</details>

<details>
<summary>✅ v17 XML Prompt Standard (Phases 85–88) — SHIPPED 2026-10-14</summary>

Every first-party prompt in the application is wrapped in XML tags like
Programming Desk (`prompts/*.xml` + `_shared/core-directives.xml` there; the
same seat-prompt shape here), and a CI gate keeps it that way. Requirements
PROM-01..PROM-08 in `milestones/v17-REQUIREMENTS.md`.

- [x] Phase 85: XML prompt standard and gate (1/1 plan) — completed 2026-10-14
- [x] Phase 86: Runtime-built prompts in XML (1/1 plan) — completed 2026-10-14
- [x] Phase 87: Static prompt documents in XML (1/1 plan) — completed 2026-10-14
- [x] Phase 88: Grok Bot import readiness re-proof (1/1 plan) — completed 2026-10-14

</details>

<details>
<summary>✅ v18 Operator posture (Phases 89-95) - shipped 2026-10-14</summary>

Accepted set from STATE.md after the operator said to continue. Requirements: milestones/v18-REQUIREMENTS.md.

- [x] Phase 89: Purple-cycle schedule (1/1 plan) - completed 2026-10-14
- [x] Phase 90: Cycle and sync backlog on durable_status (1/1 plan) - completed 2026-10-14
- [x] Phase 91: Grant conflicts slash command (1/1 plan) - completed 2026-10-14
- [x] Phase 92: Findings JSONL export (1/1 plan) - completed 2026-10-14
- [x] Phase 93: Purple-cycle lock and deadline (1/1 plan) - completed 2026-10-14
- [x] Phase 94: Readiness slash command (1/1 plan) - completed 2026-10-14
- [x] Phase 95: Audit-chain slash command (1/1 plan) - completed 2026-10-14

</details>

<details>
<summary>✅ v19 Installer bindings (Phase 96) - shipped 2026-10-15</summary>

Requirements: milestones/v19-REQUIREMENTS.md. Phase 77.1 live UAT stays user-owned.

- [x] Phase 96: Per-install Linear, Notion, and optional gateways (1/1 plan) - completed 2026-10-15

</details>

### v20 Wiring (Phases 97–103) — in progress 2026-10-21

Source evidence: `/workspace/omes-bot-wiring-audit/AUDIT.md` (read-only audit of this tree at `44b28df`). Phase 97 has offline implementation and test changes; schema/path preflight tasks in plans 97-02/97-03 remain blocked because current upstream evidence was unavailable. Phase 97 and all other v20 phases remain incomplete.

**Phase 97 goal:** Connect the Omega Prime connector to Agent Substrate safely and without turn-duration caps: explicit configuration instead of a silent localhost default, streamable-HTTP/SSE transport, exact tool argument/lease/memory contracts, a guarded settings loader, honest diagnostics, and uncapped engine/lane behavior. Prove behavior against fake servers locally, with no live network dependency.

**Requirements:**
- **W97-01 transport:** MCP streamable POST, SSE `data:` parsing, and session ID continuity.
- **W97-02 arguments/leases/memory:** exact docs-search, graph lease, memory-write version/idempotency, and memory-search repository arguments; server schema remains unverified pending execution preflight.
- **W97-03 explicit configuration/auth/URL:** unset substrate is `not_configured` with no localhost request; preserve ready binding precedence; process `SUBSTRATE_TOKEN` override precedes `SUBSTRATE_TOKEN_GROK_BOT`; warn when anonymous; validate HTTPS URLs except explicit literal-local opt-in; redact credentials.
- **W97-04 safe settings:** fixed `~/.omega-prime/settings.json`, override `OMEGA_PRIME_SETTINGS_FILE`, exact five-key allowlist, env precedence, and safe rejection of malformed, secret-shaped, tracked, worktree-internal, or group/world-writable settings files.
- **W97-05 diagnostics/degradation:** actionable failure when substrate is unset and visible tool errors rather than silent degradation.
- **W97-06 uncapped engine/liveness/cancel:** no turn/session deadline or env timeout override; use request/socket liveness detection and explicit cancellation while preserving ordinary bounded I/O waits.
- **W97-07 uncapped lanes:** `max_minutes` remains unset unless explicitly configured; preserve local routing and resource caps; persist local unset as JSON `null` without changing fleet serialization.
- **W97-08 docs/local verification:** fake-server and contract tests, execution-preflight schema confirmation, settings/auth/local-opt-in/no-cap documentation, and parent-run gates.

**Success criteria:**
1. Fake SSE MCP server verifies POST headers, `text/event-stream` data-frame parsing, and session ID continuity.
2. Tool-call tests verify `question`, end-to-end `lease_id`, `expected_version`, UUID `idempotency_key`, and optional `repo`; server-specific assertions are pinned only after schema preflight.
3. Unset configuration makes no request to `127.0.0.1:7410`, while doctor/setup fails with an actionable configuration hint.
4. Settings tests cover missing/loaded/env-precedence/secret-name/malformed/tracked/worktree-internal/loose-permission cases; rejected or missing settings leave startup degraded but operational.
5. An eligible 600-minute spec remains local without a max-minutes spill reason. Separately, an unspecified local maximum persists as `max_minutes: null`; supplied duration metadata and fleet omission semantics remain unchanged.
6. A turn longer than 120 seconds completes; dead-process liveness and explicit cancellation are detected without an inference deadline.
7. Parent-run gates pass and same-phase docs cover settings, precedence, allowlist, local opt-in, uncapped semantics, and degradation.

- [ ] Phase 97: Substrate direct connect + settings loader + no time caps (local implementation; upstream MCP schema/path verification deferred)
- [ ] Phase 98: Shared memory via substrate, Hindsight fallback

### Phase 98: Shared memory via substrate, Hindsight fallback

**Depends on:** Phase 97

**Goal:**

Deliver shared memory through local storage, Substrate, and optional Hindsight.
Recall queries local memory and configured Substrate and Hindsight independently,
then merges results with canonical-content deduplication and complete source
provenance. Local memory remains available when a remote source is missing or
unavailable; source failures remain visible instead of becoming empty results
or silent fallback. Retain is local-first, then writes to configured Substrate
for every selector, and writes to Hindsight only when Hindsight is selected.
Backend selection is a write preference, not a recall opt-out.

**Requirements:** MEM-98-01 through MEM-98-10

- [ ] **MEM-98-01 — Selector and resolution:** validate `local|substrate|hindsight`; default to Substrate only when phase 97 explicitly resolves a configured URL, otherwise local; never probe loopback defaults or silently fall back from explicit missing configuration.
- [ ] **MEM-98-02 — Merged recall and provenance:** independently query local, configured Substrate, and configured Hindsight; deduplicate canonical content while preserving every source, native score, and stable source order; preserve legacy local banks for unscoped recall.
- [ ] **MEM-98-03 — Local-first stable-identity retain:** validate before IO, persist locally first, then publish to every configured Substrate regardless of selector; use one stable operation identity and report remote refusal/failure without rolling back local data.
- [ ] **MEM-98-04 — Selected-only Hindsight writes:** always recall configured Hindsight; write to it only when selected and report failures truthfully without claiming unsupported idempotency.
- [ ] **MEM-98-05 — Truthful backend states:** report `answered`, `empty`, `not_configured`, `unreachable`, or `unauthorized` with sanitized structured diagnostics; never infer outage or authorization from empty results or exception text.
- [ ] **MEM-98-06 — Command and doctor reporting:** both memory commands and the actual lead doctor report all three named backend states, selection, and configuration; retain command failure reflects failure of any required configured remote publication, regardless of selector.
- [ ] **MEM-98-07 — Security, scope, repo, and bounds:** validate before IO, enforce repo isolation across all sources, keep Hindsight HTTPS-only and secrets broker-backed, and redact every key/error path.
- [ ] **MEM-98-08 — Runtime Hindsight and bridge cutover:** compose the real optional Hindsight service; remove the service-first bridge; retain local-only profile, replace, and remove behavior.
- [ ] **MEM-98-09 — Fake-backend tests and runtime-path smoke:** cover source states, merge, security, isolation, and partial failures through real tool/command/doctor paths against loopback fakes, never live services.
- [ ] **MEM-98-10 — Gates, docs, and receipt:** update affected docs/consumers; run the exact gates after integration and record evidence, including `rule adherence by future agents` under receipt `unverified`.

**Success Criteria:**

- [ ] Fake three-source recall merges local, Substrate, and Hindsight hits, deduplicates by canonical content, and preserves all contributing source provenance without fabricating or comparing unlike scores.
- [ ] Retain writes locally first and publishes to configured Substrate regardless of selector, using a stable idempotency key; required remote failure is explicit even when `local_saved` is true.
- [ ] Runtime composes Hindsight when configured, and the real doctor path reports all backend states.
- [ ] Both `/omega-recall` and `/omega-retain` name all three backends and expose truthful states and participation.
- [ ] Required gates are green after integration, or any remaining failures are explicitly identified as named baseline-only failures; no false green is claimed.

Phase 98 implementation was executed on its phase-specific parallel branch under the operator decision. Its selector, merged recall/provenance, local-first retention, Hindsight runtime, doctor/reporting, and docs work is being integrated after phase 97; phase 97's endpoint resolver and source-aware `memory_search` errors remain authoritative. Phase 77.1's human-owned live UAT remains open and unchanged.

- [x] Phase 99: Solo mode, Desk optional — implemented; integrated onto main after Phases 97/98
- [x] Phase 100: omp engine wiring — six reviewed plans (6/6) — completed 2026-10-20; integrated after Phase 99
- [ ] Phase 101: Real U2 LocalExecutor
- [x] Phase 102: Schedulers, dead modules, env docs — executed and verified; integrated in wiring order (PR #52)
- [x] Phase 103: Ultrathink integration and cleanup — executed and verified; integrated in wiring order (PR #46)
Phase 98 plan: [CONTEXT](phases/98-shared-memory-substrate-hindsight/CONTEXT.md),
[research](phases/98-shared-memory-substrate-hindsight/RESEARCH.md), and
executable plans [98-01](phases/98-shared-memory-substrate-hindsight/98-01-PLAN.md),
[98-02](phases/98-shared-memory-substrate-hindsight/98-02-PLAN.md),
[98-03](phases/98-shared-memory-substrate-hindsight/98-03-PLAN.md),
[98-04](phases/98-shared-memory-substrate-hindsight/98-04-PLAN.md).

### Phase 99: Solo mode, Desk optional

**Goal:** Omega Prime runs as a solo bot without requiring the Desk. Preserve
explicitly configured Desk planes as opt-in compatibility paths; do not delete them.

**Planned dependency:** Phase 98 and Phase 97's substrate docs-search wire contract
(`question`). The operator authorized parallel phase implementation on the
current checkout; this phase deliberately leaves `SubstrateClient.docs_search`
unchanged. Rebase and integrate with Phase 97 before merging this phase.
**Requirements:** G3 and G11-desk-vars from the supplied uplift (audit gap labels,
not tracker identifiers).

1. Resolve `OMEGA_PRIME_SOLO` once during runtime construction: default on for
   bot-00; `=0` restores configured Desk planes. Do not change other seats' defaults.
2. Route solo `lead_docs_search` through the shared substrate client and
   `docs_search(question=...)`; route events through substrate emit. Unsupported
   bus operations report `not_configured: solo` with an actionable hint.
3. Use Desk bus operations only with solo off and explicit, permitted Desk
   configuration. Remove the literal `127.0.0.1` bus fallback, including blocked
   binding construction. Doctor reports solo state and disabled Desk planes.
4. Make desk-gateway skill loading on-demand in source prompts/core directives;
   regenerate assembled prompts with the existing assembly tooling.
5. Replace programming-desk skill-document dependencies with verified
   substrate-hosted or existing in-repo references. If neither exists, remove
   the link with a note; fix the dead `docs/quality-gates.md` reference.
6. Document all five Desk environment variables as optional/legacy, plus solo
   flag semantics. Preserve the separate child/delegation behavior unless a
   Desk-plane dependency requires a scoped change.

**Success criteria:**

1. No code path connects to a literal `127.0.0.1` bus URL.
2. Deterministic tests prove solo docs search and events use a fake substrate,
   and solo off with Desk configuration uses the Desk planes. A substrate
   outage reports unreachable clearly without a localhost fallback.
3. The assembled bot-00 prompt no longer loads desk-gateway always.
4. Skill link validation finds no dead in-repo references; Desk environment
   variables are documented as optional.
5. Exact repository gates are green or only named, evidenced baseline failures:
   `ruff check omega_prime/`; `ruff format --check omega_prime/`;
   `mypy omega_prime/`; `pytest omega_prime/tests -q`; and, when prompts change,
   `bash omega_prime/scripts/assemble-prompts.sh --check`.

**Out of scope:** Deleting Desk code; the separate user-desk-lead connector; the
full environment table generator (Phase 102); connector restarts, deployment,
live configuration, pushes, PRs, or merges. No new packages or session/turn time
caps.

**Plans and execution:**

- [x] [99-01 — Solo routing and regression proof](phases/99-solo-mode-desk-optional/99-01-PLAN.md)
- [x] [99-02 — On-demand gateway prompt](phases/99-solo-mode-desk-optional/99-02-PLAN.md)
- [x] [99-03 — Repository-grounded skill links](phases/99-solo-mode-desk-optional/99-03-PLAN.md)
- [x] [99-04 — Optional Desk docs and link validation](phases/99-solo-mode-desk-optional/99-04-PLAN.md)

Phase execution summary: [99-SUMMARY.md](phases/99-solo-mode-desk-optional/99-SUMMARY.md).
Verification: [99-VERIFICATION.md](phases/99-solo-mode-desk-optional/99-VERIFICATION.md).

### Phase 100: omp engine wiring

**Goal:** Resolve uplift gaps G4/G5: attach Omega Prime MCP tools and real
skills to the omp engine session, and bridge rpc-ui asks to Ove live through
clarify without stale replies or user-config damage. Preserve the existing
outer turn timeout and add no new session/turn caps.

**Depends on:** Phase 99 (wiring phase 3) in the original milestone
structure, but the operator authorizes this Phase 100 run to proceed without
Phase 97–99 verification or merge gates. Phase 97 owns changes to the existing
turn timeout; preserve it here and add no new caps.

**Requirements** (local planning labels, not tracker identifiers):

- **ENG-100-01 — MCP discovery:** Place generated MCP configuration where
  omp actually reads it; resolve the server command without
  `CURSOR_PLUGIN_ROOT`. Emit `attached` or `attach_failed`; attachment
  failure is reported while the session continues without Omega tools.
- **ENG-100-02 — Ownership and cleanup:** Merge safely or back off on existing
  project configuration. Restore the prior work-tree `.omp/mcp.json` state;
  remove only run-owned artifacts, including on error/cancellation. Never
  mutate global `~/.omp/agent/mcp.json` or copy/print the shared login store.
  Generated configuration contains no secret values.
- **ENG-100-03 — Skills:** Expose real GSD and Omega skills through omp's
  discovery paths; `--skills` is a name glob, never a directory path.
- **ENG-100-04 — Live HITL:** In rpc-ui, receive `extension_ui_request`,
  route ask/select/confirm to Ove through clarify, validate answers against
  each request's schema, and emit `extension_ui_response` with its id.
  Live clarify is the decided default, not policy-file answers.
- **ENG-100-05 — Request lifecycle:** Track job/session/request identity;
  answer once, reject stale/duplicate answers, expose `ui_pending`,
  `ui_answered`, and `ui_rejected_stale`. No separate bridge deadline is
  added; the existing outer turn timeout may end a pending ask until Phase 97
  merges. Cancellation/abort remains usable.
- **ENG-100-06 — Compatibility and safety:** Accept `max`, confirmed by
  observed installed omp 18.12.3 (`18.x`) `--help`; `--help` lists `max`.
  No model session is required to establish support. Preserve shared login and
  model-role behavior. No new packages or caps, live-config changes,
  deployment, or LocalExecutor work. No policy-file auto-approval of sends,
  merges, or deploys.
- **ENG-100-07 — Verification and docs:** Document that `/skill:` needs
  rpc or rpc-ui and ask needs rpc-ui. Prove discovered tools, loaded skills,
  request lifecycle, and config restoration; run exact CI gates and name
  any independently established pre-existing baseline failures.

**Success criteria** (implementation acceptance, not achieved by planning):

1. A session tool-list test (`get_state` or fake omp) contains Omega Prime tools.
2. A test proves real GSD and Omega skills load, with `--skills` a glob, not a path.
3. A fake rpc-ui session answers an ask once, rejects a stale answer, and
   completes without hanging; validation, duplicate, and cancellation cases
   preserve the request lifecycle.
4. Work-tree `.omp/mcp.json` returns to its prior state after a run, with
   existing user configuration and shared login untouched.
5. Docs state mode requirements. Ruff check, Ruff format check, mypy, and
   the complete Omega Prime test suite are green or baseline-only, with
   prompt assembly checked if prompts change.

**Plans:** Six reviewed execution plans; all six executed and verified. Phase 100 is complete. The v20 milestone remains in progress.

- [x] 100-00 — Installed-contract evidence and prerequisite decisions (wave 1)
- [x] 100-01 — MCP attachment and ownership-aware cleanup (wave 2)
- [x] 100-03 — UI protocol and clarification lifecycle service (wave 2, parallel with 01)
- [x] 100-02 — Real skills discovery and name-glob selection (wave 3)
- [x] 100-04 — Production rpc-ui/HITL routing and operator controls (wave 4)
- [x] 100-05 — Docs, integrated verification, and execution receipt (wave 5)

**Integration note:** Phase 100 was planned against the old outer turn timeout. After integration with Phase 97 (W97-06) turns are uncapped; a cancel interrupts the turn and an operator abort gives omp one command timeout to reach `agent_end`.

**Out of scope:** Phase 101 LocalExecutor; the external agentOS runner
(note only); Phase 97 time-cap removal; deployments and connector restarts.

### Phase 102: Schedulers, dead modules, and environment documentation

Goal: close uplift gaps G9–G11 by wiring existing watchdog and pin-bump schedules, routing due prompt jobs through a delegate or blocked receipt, removing unreachable/dead modules, documenting supported environment variables, and reporting wiring status without executing scheduled work. Phase 102 was executed and verified locally and is integrated in wiring order (PR #52).

Requirements: G9-SCHED, G10-EXEC, G10-PLUGINS, G10-X, G10-REACH, G11-ENV, and G9-DOCTOR.

Acceptance criteria:
1. Tests show that the driver ticks watchdog and pin-bump schedules; due prompt work uses a fake delegate parent, or records an explicit blocked receipt when no executable delegate is available.
2. No tools module is unreachable except documented, explicitly flag-gated modules.
3. The committed environment-name/purpose table is AST-derived, and CI fails when a supported environment name is missing from the table.
4. Doctor reports disabled families and scheduled work whose runner was not observed without executing schedules; the exact requested gates are green, or each baseline failure is explicitly named.

Additional safety constraints: exec-job operations remain approval-gated; plugins require exact `OMEGA_PRIME_PLUGINS=1` opt-in and remain off otherwise; `x_tweepy` is removed while urllib X behavior is retained. Preserve approval gates for sends, posts, merges, deploys, and pin-bump mutation. Do not activate live providers or integrations.

### v21 Sandbox wiring (Phases 110-114) — in progress 2026-10-21

Task 00030 node n2 (`/sandbox/home/refs/uplift2.xml`): the merge of sbx-0's round-1 fixes into `feat/sbx-2-workspace-mount` is committed (3e7be33) but leaves follow-ups, all inside `omp-sandbox/`. Planning only in this stage; execution is one plan (110-01).

**Phase 110 goal:** Make the merged sbx-2 tree typecheck clean and fix every Greptile PR #55 inline comment that still applies at 3e7be33 — each with a regression test — while keeping both parents' behavior (sbx-0 guards and sbx-2 mount variant) intact.

**Requirements:**
- **W110-01 tsc clean:** `openshell-podman.ts` `#otherSandboxes` calls bare `os(...)` where `this.#os(...)` is meant; two implicit-any lambdas at the same site must be gone. `npx tsc --noEmit` in `omp-sandbox/` exits 0.
- **W110-02 merge preservation:** `omp-sandbox/package.json`, `src/core/core.ts`, `src/core/providers/tiers.ts` keep sbx-0's guards (single-flight `up`, `validateTiers`, guards suite in `npm test`) and sbx-2's mount variant (`workspace_host_path`, `MOUNT_TIERS`), re-checked against both parents 40338ec and 3ada70b.
- **W110-03 mounted bwrap sees GSD:** `ensureGsd` (and the same-assumption `gsdCommandsOnHost`) must target `workspaceHostPath` when a workspace is mounted, not the hidden `hostRoot/work` copy.
- **W110-04 podman uid mapping:** the mount variant must not require host uid 1000; a workspace owned by a non-1000 host user stays writable (map the host user to the policy uid or derive the policy user from the host identity).
- **W110-05 path_refused reaches callers:** `server.ts` reply mapping carries `PathRefused.code` ("path_refused") instead of collapsing it to "error".
- **W110-06 probe hygiene:** `vmRoundTrip` must not leave `.agentos-probe.txt` (or any probe artifact) in the mounted host job directory.
- **W110-07 seed streaming:** `seedFiles` must not hold every seed file's bytes in memory; copy one file at a time.
- **W110-08 valid dotdot names:** `allowedDir` must accept strictly-inside names like `..job` while still refusing `..` itself, `../` prefixes, and escapes.

**Success criteria:**
1. `cd omp-sandbox && npx tsc --noEmit` reports 0 errors.
2. `cd omp-sandbox && npm test` is all green, including one new regression test per W110-03..W110-08.
3. W110-02 verified by diffing the three merged paths against 40338ec and 3ada70b: guards and mount variant both present.
4. No test is weakened, skipped, or deleted to make anything pass; all new tests run under Node's built-in runner with fakes only (no podman, openshell, herdr, or network).

- [x] Phase 110: omp-sandbox sbx-2 merge finish (tsc clean + Greptile #55 round 2)

**Phase 111 goal:** Surface every blocked push, approval or plan gate in `waiting_on_ove` the moment it happens (task 00030 node n5; audit C10: a blocked push sat ~10 h with no item). One helper in `omega_prime/dashboard` writes the item through `locked_tasks(path, write=True)` + `_write_locked` with a stable id (repeats update, never duplicate), sets the owning task to `blocked` on raise and back to `working` on clear, and passes `ask`/`blocks` text through the secret redaction. The engine's plan/tier gates (`PlanNotAllowed`, sandbox/tier unavailable) and a push-step hook (blocked push, gh not logged in, unanswered approval) call it; execution is one plan (111-01). This is U2 in node n7's build order (U1 was Phase 110).

**Requirements:**
- **W111-01 store primitives:** `omega_prime/dashboard/status_file.py` with `locked_tasks(path, write=False)` (exclusive sidecar lock while `write=True`, yields the parsed tasks.json) and `_write_locked(data, path)` (atomic write-back) implementing the box contract: task states `queued, working, blocked, waiting_on_ove, done, failed`; `waiting_on_ove` items `{id, seq, ask, blocks, since}`; a missing file starts as `{"tasks": [], "waiting_on_ove": []}`.
- **W111-02 raise/clear helper:** `omega_prime/dashboard/blocks.py` with `raise_block(path, item_id, ask, blocks, task_id)` and `clear_block(path, item_id, task_id)`: upsert by stable `item_id` (one item per id, `seq` allocated once, `since` pinned at first raise), owning task `blocked` on raise / back to `working` on clear (a `done`/`failed` row is not resurrected).
- **W111-03 redaction:** `ask` and `blocks` pass through `redact_text` (`omega_prime/credentials/redact.py`) before writing; no token-shaped or credentialed-argv text lands in a row.
- **W111-04 engine failure wiring:** `omp_driver.run`'s failure path (reason `plan_not_allowed` or `sandbox_unavailable` — the Python face of `PlanNotAllowed` and of the sandbox tier's TS `TierUnavailable` gate) raises one block item in the same call that returns the failed `EngineResult` when the caller passed task context; no item for other reasons; without task context, behaviour is byte-identical to today.
- **W111-05 push-step hook + tests:** a push-step hook (`push_block(path, task_id, reason, detail="")` with reasons `auto_review_blocked`, `gh_not_logged_in`, `approval_unanswered`, cleared via `clear_block`) any caller can call; tests with a temp tasks.json cover: blocked push -> exactly one item in one call, repeat idempotent, `PlanNotAllowed` -> item + task blocked immediately, clear -> item gone and task working, a secret-looking string never lands in the row.

**Success criteria:**
1. A simulated blocked push creates exactly one `waiting_on_ove` item within one call; a repeat updates it (same id, same `seq`, same `since`) instead of duplicating.
2. An engine run failing with `PlanNotAllowed` writes its item and sets the owning task `blocked` in the same call (no poll delay); the `EngineResult` shape is unchanged.
3. `clear_block` removes the item and returns the task to `working`.
4. A secret-looking string passed into `ask`/`blocks`/`detail` never appears verbatim in tasks.json (dashboard redaction check).
5. No existing test weakened, skipped or deleted; tests use a temp tasks.json and fakes only (no gh, herdr, podman, network, or model calls).

- [x] Phase 111: Immediate block surfacing in waiting_on_ove

**Phase 112 goal:** Add the sbx-3 engine backend (task 00030 node n3; audit C4 + C7): a new `omega_prime/engine/sandbox_omp.py` — a small stdio client for the omp-sandbox Anda wrapper (`omp-sandbox-anda client`: newline JSON `{id, tool, args}` -> `{id, ok, result|error, code}` plus `{event: question|fallback|stage_done, stageId}` events; tools `up`, `run_gsd_stage`, `sandbox_status`, `answer_question`, `abort`, `run_check`, `export_commits`, `down`) — selected only by `OMEGA_PRIME_OMP_BACKEND=omp-sandbox` with bwrap kept as the unchanged default, mounting the job worktree only from the allowlisted workspace roots, mapping every result into the existing `EngineResult` contract (sandbox label `omp-sandbox`, model ids, exported commits), and passing stage plus requested plan through `delegate_via_engine`/`ultrathink_engine`. Execution is three file-disjoint plans: 112-01 (`omp-sandbox/` folded-ops test coverage), 112-02 (the backend under `omega_prime/engine/`), 112-03 (`omega_prime/tests/` with a fake Anda wrapper).

**Requirements:**
- **W112-01 folded-ops coverage (omp-sandbox/):** `npx tsc --noEmit` stays at 0 errors (verified green at 52ce785) and `npm test` gains coverage of the folded standalone ops against the fake omp/fake tier: `seed_repo` (git-bundle seed), `run_check` (CHECK_BINS allowlist + receipt fields), `export_commits` (bundle out plus the `no seeded repo` refusal), `py_deps` staging, and `runStage` stage/plan/model routing (`stageRoute` with a zai primary; message `/{gsdCommand} {MAGIC}\n\n{task}`).
- **W112-02 backend selection + Anda client:** `omega_prime/engine/sandbox_omp.py` speaks the wrapper stdio protocol and is selected only when `OMEGA_PRIME_OMP_BACKEND=omp-sandbox`; bwrap remains the default and is byte-unchanged when not selected; the job worktree must resolve under the allowlisted workspace roots (`OMP_SANDBOX_WORKSPACE_ROOTS`) with an engine-side pre-check before anything starts, and the wrapper's `path_refused`/tier failures map to `sandbox_unavailable`.
- **W112-03 stage + requested plan pass-through:** with the backend selected, `run` still routes through `plan_router.select`, so `stage=plan` with Z.ai requested/selected yields `zai/glm-5.3` and `stage=execute` yields `zai/glm-5.3-flash`; `delegate_via_engine` and `ultrathink_engine` accept a `plan` argument threaded through to `run`, and the chosen plan/model reach `run_gsd_stage`.
- **W112-04 one result contract:** the backend maps `stage_done`/`sandbox_status`/`export_commits` into the existing `EngineResult` (ok, final text from the stage's `lastText`, `stage`, `sandbox: "omp-sandbox"`, plan/provider/model ids, exported commits recorded without changing the dataclass shape); `PlanNotAllowed` and wrapper/tier unavailability surface as today's `plan_not_allowed`/`sandbox_unavailable` reasons so `run()`'s phase-111 wiring raises the one `waiting_on_ove` block; `probe()` reports the backend's readiness honestly.
- **W112-05 fake-Anda tests:** `omega_prime/tests/` gains a fake Anda wrapper script (no podman, no Rust build, no model calls) and tests for: plan->execute ordering on one job, abort mid-stage, tier unavailable, plan not allowed, results landing back in the job worktree (export applied), no secret in receipts/events, and bwrap behaviour unchanged when the env is unset.

**Success criteria:**
1. With `OMEGA_PRIME_OMP_BACKEND=omp-sandbox`, an engine `run` drives a plan stage then an execute stage through the (fake) Anda wrapper on the chosen models, and the returned `EngineResult` reports `sandbox="omp-sandbox"`, the stage, the model ids, and the exported commits (node n3 acceptance).
2. With the env unset, every existing engine test passes unchanged and `run` still wraps omp in bwrap.
3. `PlanNotAllowed` and tier/wrapper-unavailable runs return the existing reasons and raise exactly one `waiting_on_ove` item each when task context is present (phase-111 helper, unchanged).
4. A worktree outside the allowlisted roots is refused before any sandbox starts.
5. `cd omp-sandbox && npx tsc --noEmit` exits 0 and `npm test` is green including the new folded-ops tests; `python3 -m pytest -q -p no:cacheprovider omega_prime/tests/<new file>` is green; no existing test weakened, skipped or deleted; fakes only (no podman, openshell, herdr, gh, network, or model calls).

- [x] Phase 112: omp-sandbox engine backend (sbx-3) — completed 2026-10-21 (audit C4 + C7 → PASS; C3 reachable per-run via engine_plan; default ChatGPT-first stage routing unchanged)

**Phase 113 goal:** Make sandbox runs visible and steerable (task 00030 node n4; audit C8 + C9, and C10's question half): routine- and tool-launched engine runs through the sbx-3 backend open one Herdr pane per run (labelled "{task} {stage}", live event stream; tmux fallback when herdr is missing), write one tasks.json row per run through `locked_tasks` + `_write_locked` (state `working` on start, `last_activity_at` on each event, `done`/`failed` with a receipt on finish, `herdr_pane` recorded), and forward GSD follow-up questions to `waiting_on_ove` through the phase-111 helper with the answer piped back via the wrapper's `answer_question` into the same live session. `delegate_task` (`omega_prime/agent/delegate.py`) and the ultrathink_turn routine (`omega_prime/routines/ultrathink_turn.py`) thread task context and the requested plan onto the backend when it is selected; planning only in this stage, execution is three file-disjoint plans (113-01/02/03). This is U4 in node n7's build order (U1 = Phase 110 ✅, U2 = Phase 111 ✅, U3 = Phase 112 ✅).

**Requirements:**
- **W113-01 Herdr pane launcher:** a new `omega_prime/dashboard/herdr_launch.py` runs `herdr workspace create --cwd DIR --label LABEL --no-focus` then `herdr pane run PANE CMD` (CMD streams the run's events), parses the pane id from stdout, and falls back to the engine's tmux pattern when herdr is missing or fails; a missing pane never fails the run. No `omega_prime/dashboard/herdr_launch.py` exists today, so this stage creates it with that CLI contract.
- **W113-02 tasks.json row per run:** a new `omega_prime/dashboard/run_rows.py` writes the run's row through `locked_tasks(path, write=True)` + `_write_locked`: row created/moved to `working` with `herdr_pane` on start, `last_activity_at` stamped on each event, terminal `done`/`failed` with a redacted receipt (job id, stage id, ok, export summary) on finish; unknown fields on other rows pass through untouched.
- **W113-03 question round-trip:** a `question` wrapper event raises exactly one `waiting_on_ove` item through the phase-111 helper (stable id per question, ask redacted, owning row blocked); the run then polls the store, and when the item carries an answer pipes it back with the wrapper's `answer_question` (`stage_id` + `request_id`) into the same live session and clears the item.
- **W113-04 product-caller routing:** `delegate_task` reads the parent's task context and requested plan attributes and `execute_ultrathink` reads them from its env, both threaded through `delegate_via_engine`/`ultrathink_engine` into `run(tasks_path=…, task_id=…, plan=…)`; the backend wires those into the pane label, the row and the question items; bwrap default behaviour and entry-point defaults are unchanged.
- **W113-05 fake-visible tests:** the fake Anda wrapper's question behavior waits for `answer_question` (with `requestId`) before `stage_done`, and tests with a temp tasks.json and a fake herdr runner cover: row created working → done/failed with `last_activity_at` advancing, pane opened with the "{task} {stage}" label and recorded on the row, question → one item → answered → `answer_question` called with the right ids → item cleared → run completes, tmux fallback when the fake herdr is absent, no secret-shaped value in rows/receipts, and the phase-112 question-event pin flipped to the n4 contract (stronger assertions, documented cutover).

**Success criteria:**
1. A routine-launched sandbox run shows a Herdr pane and a tasks.json row that moves `working` → `done`/`failed` within one poll of each event (node n4 acceptance).
2. A GSD question appears in `waiting_on_ove` and its answer resumes the run through `answer_question` into the same live session; the item clears on answer.
3. When herdr is missing, tmux and the tasks.json row still show progress; a pane failure never fails the run itself.
4. With `OMEGA_PRIME_OMP_BACKEND` unset, every existing engine test passes unchanged (bwrap default untouched); `delegate_task`/`ultrathink_turn` defaults are unchanged without task context.
5. `python3 -m pytest -q -p no:cacheprovider omega_prime/tests/<files>` green with a temp tasks.json, a fake herdr runner and the fake Anda wrapper only (no herdr, podman, gh, network, or model calls); no existing test weakened, skipped or deleted — the one phase-112 pin that asserted the n4 boundary is updated to assert the n4 contract instead.

- [x] Phase 113: Sandbox runs visible in Herdr and tasks.json

**Phase 114 goal:** Prove the whole wiring end-to-end (task 00030 node n7 / `U5`; audit re-run C1..C13): a hermetic e2e test (`omega_prime/tests/test_sandbox_e2e.py`) drives Omega Prime's own loop — the `ultrathink_turn` routine (or the delegate path) — through the sbx-3 backend with a fake Anda wrapper and a fake omp: it starts a throwaway GSD project in a temp allowlisted workspace, plans on `zai/glm-5.3`, builds on `zai/glm-5.3-flash`, exports the commits back into the job worktree, finishes its tasks.json row `done` and records a herdr pane id; a forced `PlanNotAllowed` (Z.ai not allowlisted) shows in `waiting_on_ove` immediately with the owning row `blocked`. A separate opt-in marker/env runs the same harness against the real `omp-sandbox-anda` binary on the host. `docs/omp-sandbox-engine.md` documents how to select the backend, the env names (never values) and the visibility contract; `.planning/phases/114-sbx5-e2e/114-AUDIT-RERUN.md` re-runs audit C1..C13 expecting every FAIL to flip PASS except the push path (C13) until Ove unblocks it.

**Requirements:**
- **W114-01 hermetic e2e happy path:** `omega_prime/tests/test_sandbox_e2e.py` (new file; imports the established fixtures from `test_engine.py`/`test_engine_omp_sandbox.py` without editing them) drives `execute_ultrathink(env)` (or `delegate_task` — the plan pins which and why) through two consecutive stages — `plan` then `execute` — against the fake Anda wrapper in a temp workspace that is a seeded git repo (the throwaway GSD project); the fake stage work creates GSD-shaped project files and commits them, so the test asserts: the wrapper receipts show `run_gsd_stage` with model `zai/glm-5.3` (plan stage) and `zai/glm-5.3-flash` (execute stage); the exported commits land back in the job worktree (`git log` grows, the created files are present); the run's tasks.json row finishes `done` with a receipt; the row records the `herdr_pane` id the fake herdr printed; the engine results report `sandbox="omp-sandbox"` with the per-stage model ids. No herdr, podman, gh, openshell, network or model calls.
- **W114-02 forced block e2e:** in the same file, with Z.ai not allowlisted (`OMEGA_PRIME_OMP_ALLOW_ZAI` absent from the run env), the same routine path returns `plan_not_allowed` and exactly one `waiting_on_ove` item exists in the temp store when the call returns (immediate, no poll delay), the owning row `blocked`; the item's `ask`/`blocks` text passes the dashboard redaction check and carries no env value.
- **W114-03 real-binary opt-in:** a marker/env (exact name pinned by the plan) un-skips a test that runs the same harness against the real `omp-sandbox-anda` binary on the host (binary via the existing `OMEGA_PRIME_OMP_SANDBOX_ANDA` override or PATH); without the marker the test skips with a reason naming the marker; the opt-in path never prints consent/API env values (presence/truthiness only). Host-only — it must never run in this sandbox.
- **W114-04 engine docs page:** `docs/omp-sandbox-engine.md` (new) documents how to select the omp-sandbox backend (`OMEGA_PRIME_OMP_BACKEND=omp-sandbox`, bwrap default unchanged), every env name the backend and visibility wiring read (names and semantics only — never values), the stage→model routing for requested Z.ai, the workspace allowlist, the result/export contract, and the visibility contract (pane label, row lifecycle, question round-trip, waiting_on_ove blocks); it joins `docs/SUMMARY.md` and passes `test_docs.py`/`test_public_repo.py` (top-level heading, resolving links, SUMMARY parity, fenced commands naming real modules).
- **W114-05 audit re-run table:** `.planning/phases/114-sbx5-e2e/114-AUDIT-RERUN.md` (new) lists audit C1..C13 with one runnable command per criterion and the expected result after this phase — PASS everywhere the phases 110-113 work landed it, except the C13 push path (stays blocked until Ove unblocks gh/push) — plus where each criterion's live proof lives (this phase's e2e test vs the phase 110-113 suites vs host-only evidence); the read-only refs under `/sandbox/home/refs/` stay untouched.

**Success criteria:**
1. `python3 -m pytest -q -p no:cacheprovider omega_prime/tests/test_sandbox_e2e.py` is green hermetically: one command from Omega Prime's own routine loop drives plan on `zai/glm-5.3` then execute on `zai/glm-5.3-flash` through the backend, the exported commits land in the job worktree, and the run is visible throughout (row `working`→`done`, `herdr_pane` recorded) — node n7 acceptance, AC3 + AC4 shape.
2. A forced `PlanNotAllowed` run produces exactly one `waiting_on_ove` item in the same call with the owning row `blocked` (AC5 shape at the routine level); no poll delay.
3. Without the opt-in marker the real-binary test skips with a reason naming the marker; with the marker set on the host it drives the real wrapper; no consent/API env value is printed, logged or committed anywhere.
4. `docs/omp-sandbox-engine.md` passes the docs suites and documents backend selection, env names without values, and the visibility contract; `docs/SUMMARY.md` links it exactly once.
5. `114-AUDIT-RERUN.md` covers C1..C13 with runnable commands and expected results (all PASS except C13); `python3 -m pytest -q -p no:cacheprovider omega_prime/tests/test_docs.py omega_prime/tests/test_public_repo.py` stays green; no existing test weakened, skipped or deleted.

- [x] Phase 114: Sandbox steering end-to-end (sbx-5) — completed 2026-10-21 (audit re-run PASS at every proof site except C13 push, blocked on Ove; hermetic e2e: the ultrathink routine drives plan zai/glm-5.3 then execute zai/glm-5.3-flash through the backend, exports land, rows/panes done, forced plan gate raises one immediate waiting_on_ove item; omp-sandbox tsc 0 errors, npm test 27/27)

<details>
<summary>🔄 v22 Agent Tasks Harness wave-phases (Phases 123–202) — RECORDED 2026-12-18</summary>

One phase directory per legacy wave of the Agent Tasks Harness programme (Agent Tasks Space task 14), plus the four owner-named gaps from the original SOTA commission — 80 phase directories, each carrying its wave’s recorded prompt and status. Statuses are as recorded in the Space on 2026-12-18.

- [x] Phase 123: Wave 1 — Staleness SLA engine + feed-dark badge — landed
- [x] Phase 124: Wave 2 — One-command programme scaffolding — landed
- [x] Phase 125: Wave 3 — True push streaming — landed
- [x] Phase 126: Wave 4 — Tamper-evident audit log — landed
- [x] Phase 127: Wave 5 — Two-way tracker sync — landed
- [x] Phase 128: Wave 6 — Cost and capacity telemetry — landed
- [x] Phase 129: Wave 7 — Fleet command view + global search — landed
- [x] Phase 130: Wave 8 — Enterprise shell — landed
- [x] Phase 131: Wave 9 — Timeline replay + diff view + natural-language query — landed
- [x] Phase 132: Wave 10 — Anomaly detection + dependency graph — landed
- [x] Phase 133: Wave 11 — In-Space actions + approval inbox — landed
- [x] Phase 134: Wave 12 — What-if simulation + budgets/circuit breakers — landed
- [x] Phase 135: Wave 13 — Scheduled digests + mobile glance mode — landed
- [x] Phase 136: Wave 14 — Gate evidence attachments + independent verifier — landed
- [x] Phase 137: Wave 15 — Decision log + Space regression watch — landed
- [x] Phase 138: Wave 16 — Status pages + chat bridges + subscriptions — landed
- [x] Phase 139: Wave 17 — Auto post-mortems + pattern mining — landed
- [x] Phase 140: Wave 18 — Command palette + custom dashboards + webhook API — landed
- [x] Phase 141: Wave 19 — Multi-agent attribution + SLOs + conditional alerts — landed
- [x] Phase 142: Wave 20 — Programme packs + templates library + self-audit + voice briefing — landed
- [x] Phase 143: Wave 21 — Motion core — live ticker, presence, animated progress, toasts — landed
- [x] Phase 144: Wave 22 — Omp identity — terminal theme, density/font controls, shortcuts, focus mode — landed
- [x] Phase 145: Wave 23 — NATS JetStream transport — landed
- [x] Phase 146: Wave 24 — Harness consumers — health page, rules engine, owner-reply ingestion — landed
- [x] Phase 147: Wave 25 — Data display — call tree, inline diffs, hover cards, sparklines — landed
- [x] Phase 148: Wave 26 — Harness event bus core — typed events, append-only log, schema registry, DLQ — landed
- [x] Phase 149: Wave 27 — Interaction robustness — real kanban drag, virtualised threads, skeleton states — landed
- [x] Phase 150: Wave 28 — Internal Browser — landed
- [x] Phase 151: Wave 29 — THE PLANNER + task rename + Linear/Notion nesting — landed
- [x] Phase 152: Wave 30 — Start Tasks from Agent Tasks + code-edit visibility — landed
- [x] Phase 153: Wave 31 — Uplift visualiser — landed
- [x] Phase 154: Wave 32 — IDE shell — file explorer + terminal panel — landed
- [x] Phase 155: Wave 33 — Slash command library — landed
- [x] Phase 156: Wave 34 — CI/CD live events — landed
- [x] Phase 157: Wave 35 — Swarm connection — landed
- [x] Phase 158: Wave 36 — Data plane — TimescaleDB, Databend, AutoMQ, GreptimeDB — landed
- [x] Phase 159: Wave 37 — Tool connectivity indicators — landed
- [x] Phase 160: Wave 38 — Substrate connection + Live Session Steering UI — landed
- [x] Phase 161: Wave 39 — Streaming view — Omp-style stream with per-type colour theme — landed
- [x] Phase 162: Wave 40 — WhatsApp notifications — landed
- [x] Phase 163: Wave 41 — Kanban Board View — landed
- [x] Phase 164: Wave 42 — HITL cards on blocks — landed
- [x] Phase 165: Wave 43 — Font + dual theme — Greptile typeface, Emerald dark / Dark Purple light — landed
- [x] Phase 166: Wave 44 — Uplifted prompt viewer — landed
- [x] Phase 167: Wave 45 — Device toasts for Agent Tasks — landed
- [x] Phase 168: Wave 46 — Ship Room — landed
- [x] Phase 169: Wave 47 — Loop Cockpit — landed
- [x] Phase 170: Wave 48 — Seat Roster — landed
- [x] Phase 171: Wave 49 — Commission Workbench — landed
- [x] Phase 172: Wave 50 — Burn Guard panel — landed
- [x] Phase 173: Wave 51 — Realm Manager — landed
- [x] Phase 174: Wave 52 — Memory Inspector — landed
- [x] Phase 175: Wave 53 — Model Router Console — landed
- [x] Phase 176: Wave 54 — Fork & rewind — landed
- [x] Phase 177: Wave 55 — Core Work-Order Desk — landed
- [x] Phase 178: Wave 56 — Overnight Queue & voice control — landed
- [x] Phase 179: Wave 57 — Design system — token-driven — landed
- [x] Phase 180: Wave 58 — Motion with physics — landed
- [x] Phase 181: Wave 59 — IDE-grade app chrome — landed
- [x] Phase 182: Wave 60 — Micro-interaction finish — landed
- [x] Phase 183: Wave 61 — Instant-feel performance — landed
- [x] Phase 184: Wave 62 — Quiet states & accessibility — landed
- [x] Phase 185: Wave 63 — Sound & haptics — landed
- [x] Phase 186: Wave 64 — Solana devnet proof anchoring — landed
- [x] Phase 187: Wave 65 — Time-travel metrics — landed
- [x] Phase 188: Wave 66 — The Estate River — landed
- [x] Phase 189: Wave 67 — BendSQL analytics console — landed
- [x] Phase 190: Wave 68 — Computed health scores — landed
- [x] Phase 191: Wave 69 — Predicted blocks — landed
- [x] Phase 192: Wave 70 — Lynx companion — design + thin prototype — landed
- [x] Phase 193: Wave 71 — Muse Desktop view — landed
- [x] Phase 194: Wave 72 — Add-prompt chat window + slash-command palette — landed
- [x] Phase 195: Wave 73 — Dashboard shell (left side menu) + proper Terminal — landed
- [ ] Phase 196: Wave 74 — Console into the Omega-Prime repo, repo-first from now — at gate
- [ ] Phase 197: Wave 75 — Vendored pinned command registries (no submodules) — at gate
- [x] Phase 198: Wave 222 — Orderless waves — the Planner has no sequence — landed
- [x] Phase 199: Gap — Slash commands in chat — landed
- [ ] Phase 200: Gap — Clunky UI — pending
- [x] Phase 201: Gap — “Random things” — orphan surfaces — landed
- [x] Phase 202: Gap — A proper Terminal — landed

</details>
