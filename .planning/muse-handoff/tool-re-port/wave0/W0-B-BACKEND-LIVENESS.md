# W0-B — Backend Liveness Verification: DeskLanes / KanbanOS / ClippyOS

- **Wave:** 0(b), Cosmo tool re-port build programme. **READ-ONLY check** — no code edited, no tag checked out (git show / ls-tree only), no service touched.
- **Date:** 2026-12-29 (AEDT), checks run live on Texas via `~/workspace/vps-ssh/texas-ssh.sh`.
- **Question gated:** Wave 8 restores the generic `app_*` tools (`app_api_smoke`, `app_supabase_query`, `app_push_test`, `app_feature_flags`, `app_crash_reports`, `app_scoreboard_get`, `app_store_listing_get`, `app_render_job_status`), which are HTTP clients of the DeskLanes, KanbanOS and ClippyOS app backends. Are those backends live services today?

## What the Python-era clients actually called (source evidence)

Source: Cosmo repo, tag `python-build-final-2026-12-23`, `omega_prime/tools/packs.py` (read via `git show`), pack contracts `omega_prime/contracts/tool-packs/{desklanes,kanbanos,clippyos}.yaml`.

- Base URL: **none hard-coded.** `PacksContext.api_bases` defaults to empty; bases were injected from the env var `OMEGA_PRIME_PACK_API_BASES_JSON` (`omega_prime/mcp_server.py:1289`, `omega_prime/engine/jobs.py:181` at the tag). With no base configured, every backend returns `not_configured` ("{app} API base is not configured").
- Endpoints (all relative to the per-app base), from `packs.py`:
  - `GET /health` — `app_api_smoke` (header `X-Desk-Environment`)
  - `POST /desk/query` — `app_supabase_query` (read-only SQL guard)
  - `POST /desk/push-test` — `app_push_test`
  - `GET /desk/flags?environment=` — `app_feature_flags`
  - `GET /desk/crashes?platform&since_hours&limit` — `app_crash_reports`
  - `GET /api/scoreboard?limit=` — `app_scoreboard_get` (DeskLanes pack)
  - `GET /desk/store-listing?store&locale` — `app_store_listing_get` (DeskLanes pack)
  - `GET /api/render-jobs/{job_id}` — `app_render_job_status` (ClippyOS pack)
- Nested packs: DeskLanes 5 tools, KanbanOS 5, ClippyOS 4 (per the pack YAMLs at the tag).

**No configured base exists today (evidence):** `systemctl show cosmo-host.service -p Environment` on Texas lists `XDG_RUNTIME_DIR`, `REALM_*`, `COSMO_APP_ROOT` — no `OMEGA_PRIME_PACK_API_BASES_JSON`. So even a restored client would start from `not_configured` unless a base is supplied.

**No current repo implements the pack endpoints (evidence):** tracked-file grep on Texas (`git grep -nE "desk/query|desk/flags|desk/crashes|desk/push-test|desk/store-listing|api/scoreboard|api/render-jobs|/health"`) returned **zero hits in desklanes**, and only unrelated hits in kanbanos (test fixtures, a debug server's `/api/health`) and ClippyOS (a UI `/health` page, `scripts/qa-health.ts` browsing a page) — no `/desk/*`, `/api/scoreboard` or `/api/render-jobs` route exists in any of the three current codebases.

---

## DeskLanes — **DEAD**

- **Repo:** `/home/administrator/src/repos/desklanes` (exists; Next.js app; `ls -ld` Dec 22). Last commit `f71d5ba 2026-09-28` (`git log -1`).
- **Service state (Texas):**
  - `systemctl list-units --all | grep -iE "desk|kanban|clippy"` → no desklanes unit. The only "desk" unit, `desk-gateway.service`, is the *Programming Desk* gateway (`WorkingDirectory=/data/opt/desk-gateway/programming-desk/services/desk-gateway`) and is `Active: inactive (dead)`, `disabled` (`systemctl status desk-gateway.service`).
  - `docker ps` (full list captured) → no desklanes container. The listener on the Next.js default port, `127.0.0.1:3000`, is the docker container `sandchest-web-1` (`127.0.0.1:3000->3000/tcp`), not DeskLanes.
  - No nginx vhost for desklanes (`/etc/nginx/sites-enabled/` grep: forge, review, desk.swcstudio.space→127.0.0.1:8791, substrate, sandchest, ultrathink, ci — no desklanes).
  - No process matching desklanes (`ps aux | grep -iE "desklanes|kanbanos|clippy"` → only kanbanos build/omp processes, see below).
- **Probes (from Texas):**
  - `GET http://127.0.0.1:3000/health` → **HTTP 404** (that listener is sandchest-web; body is a Next.js page, not a DeskLanes API).
  - `GET http://127.0.0.1:3000/api/scoreboard?limit=1` → **HTTP 404**.
  - External deployment named in the pack contract, `desklanes.lol`: `GET https://desklanes.lol/health` → **HTTP 402, body "Payment required / DEPLOYMENT_DISABLED"** (Vercel). Same 402/DEPLOYMENT_DISABLED for `https://desklanes.lol/api/scoreboard?limit=1` and `https://desklanes.lol/desk/flags?environment=staging`.
- **Verdict: DEAD.** No service on Texas, no `/desk/*` or scoreboard route in the repo, and the public Vercel deployment is disabled. All 5 DeskLanes pack tools would fail.

## KanbanOS — **DEAD** (as an app backend; the repo itself is an actively developed desktop/CLI codebase, not a running API service)

- **Repo:** `/home/administrator/src/repos/kanbanos` (exists; last commit `efe0076c5 2026-12-29 07:25 +1100`, merge PR #140 — active development today).
- **Service state (Texas):**
  - No kanbanos systemd unit. The only match, `kanban-sync.service` (`active (running)` since 2026-12-24), is a different thing: "Linear webhook listener (pending-set for the Task Manager Kanban pull sync)", `ExecStart=/usr/bin/python3 /data/opt/kanban-sync/listener.py serve`, listening on `127.0.0.1:8797` (its own journal line).
  - `docker ps` → no kanbanos container.
  - The KanbanOS web/server's own default port is **3030** (`packages/server/src/entry-http.ts:18`: `Number(process.env["PORT"]) || 3030`). Port 3030 does **not** appear in `ss -ltnp` output.
  - Processes matching "kanbanos" are an `omp --resume=…kanbanos…` session, a standby embed script on port 3458 (`connectors/substrate/infra/vps/embed-standby/standby.py --bridge-only`), and a `pnpm --filter @kanbanos/kanbanos-cua build` + `tsc` build in progress — **no KanbanOS server process**.
- **Probes (from Texas):**
  - `GET http://127.0.0.1:3030/health` → **HTTP 000 (connection refused)** — nothing listening.
  - `GET http://127.0.0.1:3030/desk/flags?environment=staging` → **HTTP 000 (connection refused)**.
  - `GET http://127.0.0.1:8797/health` → **HTTP 404 `{"error": "not_found"}`** and `GET http://127.0.0.1:8797/desk/flags?environment=staging` → **HTTP 404** (the kanban-sync listener answers, but it is not the KanbanOS app API and has no pack endpoints).
- **Verdict: DEAD.** No KanbanOS API service runs on Texas, its server port refuses connections, and the repo contains no `/desk/*` routes. All 5 KanbanOS pack tools would fail. (The similarly-named kanban-sync listener is live but unrelated.)

## ClippyOS — **PARTIAL** (web app live; the pack API the clients call does not exist — for Wave 8 purposes the backend is effectively dead)

- **Repos:** `/home/administrator/src/repos/ClippyOS` (main checkout; last commit `0bce963 2026-12-25`) and `/home/administrator/src/repos/clippyos` (empty directory, Oct 28 — `ls` shows no contents).
- **Service state (Texas):**
  - No clippy systemd unit (`systemctl list-units` grep), no clippy docker container (`docker ps`), no nginx vhost, no clippy process.
  - Its dev script would listen on 8080 (`package.json`: `vite dev --host 0.0.0.0 --port 8080`); on Texas `127.0.0.1:8080` is the docker container `substrate-prod-tei` (`127.0.0.1:8080->80/tcp`), not ClippyOS.
  - The app's published host, from its own source (`src/lib/app-hosts.test.ts`: `clippyos.grok.me`, `BETTER_AUTH_URL=https://clippyos.grok.me`), is served externally (Vercel — `vercel.json` present in repo).
- **Probes (from Texas):**
  - `GET http://127.0.0.1:8080/health` → **HTTP 200, empty body** — that is the TEI container's health route, not ClippyOS. `GET http://127.0.0.1:8080/desk/crashes?limit=1` → **HTTP 404**; `GET http://127.0.0.1:8080/api/render-jobs/test1234` → **HTTP 404**.
  - `GET https://clippyos.grok.me/health` → **HTTP 200, HTML page** (`<title>`/og tags for "ClippyOS") — the SPA/web frontend answering, not an API health payload.
  - `GET https://clippyos.grok.me/desk/crashes?limit=1` → **HTTP 404** (HTML error page).
  - `GET https://clippyos.grok.me/api/render-jobs/test1234` → **HTTP 404** (HTML error page).
- **Verdict: PARTIAL.** The ClippyOS web application is live at `clippyos.grok.me` (200), but **every endpoint the pack clients call is missing**: `/health` returns the SPA's HTML rather than an API response, and `/desk/crashes` and `/api/render-jobs/{id}` return 404. None of the 4 ClippyOS pack tools (`api_smoke` as an API check, `render_job_status`, `push_test`, `crash_reports`) would work against it. No ClippyOS service runs on Texas at all.

---

## Summary for the Wave 8 gate

| Backend | Repo on Texas | Service on Texas | Pack endpoints answer anywhere checked | Verdict |
|---|---|---|---|---|
| DeskLanes | `/home/administrator/src/repos/desklanes` | None (no unit/container/port/vhost) | No — local 3000 is sandchest-web (404s); `desklanes.lol` = 402 DEPLOYMENT_DISABLED | **DEAD** |
| KanbanOS | `/home/administrator/src/repos/kanbanos` | None (server port 3030 refused; kanban-sync on 8797 is a different service) | No — 000 on 3030, 404 on 8797, no `/desk/*` in code | **DEAD** |
| ClippyOS | `/home/administrator/src/repos/ClippyOS` (+ empty `clippyos/`) | None on Texas; web app live externally at clippyos.grok.me | No — `/health` = SPA HTML, `/desk/crashes` + `/api/render-jobs/*` = 404 | **PARTIAL** (frontend only; pack API absent) |

**Gate implication (fact, from the evidence above):** no backend currently serves the `app_*` pack API. Restoring the generic clients in Wave 8 would produce tools that return `not_configured` (no `OMEGA_PRIME_PACK_API_BASES_JSON` is set) or fail against every probed base. Per TRIAGE §6.1's own rule, packs whose backend is dead drop to DEFER — on this evidence that is all three, with ClippyOS the only one having any live service at all (its web frontend).

**Method notes / caveats:**
- Probes were single light curls from Texas itself; no load or repeated hammering. One artefact to ignore: in the first probe batch, the response-body file shown for the two HTTP 000 (connection-refused) probes was a stale file left by the preceding successful probe — the HTTP 000 codes themselves are the evidence for those two.
- `docker ps` output was captured in full; the ~27 running containers are substrate/continuum/hindsight/sandchest/langfuse services — none named or mapped for desklanes, kanbanos or clippyos.
- External probes were limited to the two hosts named in the sources themselves: `desklanes.lol` (pack YAML comment) and `clippyos.grok.me` (ClippyOS source). No public host for a KanbanOS app API is named in its repo (grep of `*.md` found none), and none was guessed.
