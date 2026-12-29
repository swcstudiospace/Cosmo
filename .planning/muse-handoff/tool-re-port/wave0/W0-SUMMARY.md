# Wave 0 — Verification & vessel foundation: SUMMARY (closes Wave 0)

Wave 0 builds no tools. It closes when all five verification records exist with evidence. All five exist:

## (a) OD-1 — vessel split: TAKEN (owner-ruled at commissioning)
The three-vessel pattern stands (NIF = bounded compute · PORT = network/subprocess/session · ELIXIR = host-state orchestration), as amended by the owner's 2026-12-29 07:12 clarification: vessel/language per tool is the build's engineering call within that shape. Recorded in RULING.md. No ELIXIR item is re-vesselled.

## (b) Backend liveness — record: W0-B-BACKEND-LIVENESS.md
- **DeskLanes — DEAD.** Repo present (last commit 2026-09-28); no unit/container/port/vhost on Texas; public deployment returns HTTP 402 DEPLOYMENT_DISABLED on every probed pack endpoint.
- **KanbanOS — DEAD as an app backend.** Repo actively developed, but nothing serves its API (port 3030 refuses; the live kanban-sync.service is a Linear webhook listener, not the app API); the repo contains no `/desk/*` routes.
- **ClippyOS — PARTIAL, effectively dead for Wave 8.** Web app live externally (clippyos.grok.me, 200), but `/health` returns SPA HTML and the pack endpoints 404 — none exist.
- Cross-cutting: `git grep` over all three current repos finds **no implementation of any `/desk/*`, `/api/scoreboard` or `/api/render-jobs` route** — the server-side API surface the Python clients called does not exist in the current app codebases. `OMEGA_PRIME_PACK_API_BASES_JSON` is also unset in the current host environment.
- **Consequence (per TRIAGE §6.1's own rule, carried into SCOPE §2):** all three packs drop to DEFER. **Wave 8 does not start** under this commission — see Named Decision ND-1 below. Wave 4's machinery is unaffected (built and proven on fixture packs).

## (c) Scheduler audit — record: W0-C-SCHEDULER-AUDIT.md
**Verdict: SUPERSEDED.** `Agent.Scheduler` already implements Prime heartbeat semantics in full (persisted jobs carrying session_id + prompt + interval; tick re-enters the named session via `Agent.submit(..., lane: "continuation", source: "runtime")`; claim-before-delivery, catch-up collapse, full lifecycle). `heartbeat_*` needs no engine build. The only missing piece is a model-facing write surface named `heartbeat_*`/`cron_job_create` — already Wave 2 scope (`cron_job_create`/`cron_job_remove` RESTORE). This settles the `heartbeat_*` DEFER on the SUPERSEDED side, consistent with OD-7's ruled default (heartbeat stays estate-side).

## (d) Batch-planning audit — record: W0-D-BATCH-PLANNING-AUDIT.md
- **Batch segmentation: PRESENT.** The Rust turn kernel already segments model batches by effect class (read-class runs fan out concurrently; non-read calls are singleton barriers; model order preserved) — matching the Python contract. That half of the TRIAGE §2.3 DEFER resolves as already-built.
- **Tool search / discovery: ABSENT.** The roster is fixed per session; no capability lookup, dynamic mounting or search exists. A genuine gap vs the Python `tool_search.py` — see Named Decision ND-2.

## (e) Tempest gateway check — record: W0-E-TEMPEST-CHECK.md
**Verdict: PRESENT-NOT-RUNNING (residual traces only).** No unit, container, process or listener on the documented loopback port 3333; the gateway was a user desktop app (Oct-2026 residue under ~/.t3mp3st etc.), not an estate service. The `tempest_*` DEFER blocker is confirmed and sharpened: revival would be a fresh service-install decision, not a restart. `tempest_*` were never in the 62-item set; no wave is affected.

## Named decisions arising from Wave 0 (for the main seat — nothing here is silently dropped)
- **ND-1 (Wave 8 / the 8 generic `app_*` backends + 14 nested instances):** Wave 0(b) proves all three backends dead AND their `/desk/*` API surface absent from the current app codebases. Per the scoping's own gate rule, the packs drop to DEFER and Wave 8 does not start. Reviving it would require building the server-side endpoints in the desklanes/kanbanos/ClippyOS repos (outside this programme's lane and scope) — a separate commission if the owner wants it. The 8 generic backends are therefore DEFERRED-BY-EVIDENCE (8 of 62 items), not built pointing at nothing. Wave 4 machinery proceeds on fixture packs.
- **ND-2 (tool search):** verified ABSENT — a real capability gap the Python build had. It sits in DEFER, outside the commissioned 62. If the owner wants it, it enters as an additional wave under OD-12; the Wave 4 pack machinery (dynamic mounting) is its natural neighbour. Not built under this commission; not dropped silently.

## Wave 0 close
All five records exist with cited evidence. Wave 0 closes. Wave 1 (ELIXIR desk core, 18 tools) opens.
