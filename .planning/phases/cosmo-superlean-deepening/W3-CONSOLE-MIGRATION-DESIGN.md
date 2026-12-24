# W3 Tranche 3 — Console Migration Design

Programme: **cosmo-superlean-deepening** · Wave: W3 (unsupported-code
migration), tranche 3 of 4 · Decision implemented: W1 design §2 W3
tranche 4 / **D5** (Console migration is staged: design + server tranche
plan here; the tail is carried honestly in the register, never forced
into one wave).

Status: **DESIGN ONLY.** This document changes no console code, no host
code, and no deployment. Every tranche it names is a separate future PR.

Evidence point: Texas checkout of record
`/home/administrator/src/repos/Omega-Prime` @ `origin/main`
`1e8f4b3f` (W2 skills PR #216 landed), read 2026-12-24. Line counts
below were re-measured at this head; where they differ from the W1
census (`753f2d0e`), the new number is used and the delta is noted.
All paths are repo-relative unless stated.

---

## 1. What the Console actually is today

### 1.1 Identity

The Console is the TypeScript source of the **Cosmo Space**
(`console/space.json`: name `Cosmo`, slug `agent-tasks`,
`runtime: "typescript"`, `platformVersion: 33`, entry
`client/dist/index.html`) — the Agent Tasks Harness: programme threads,
waves, tool-call receipts, the event bus, planner, IDE shell and the
rest of the Harness surfaces (`console/README.md`, Layout section).
It is **a separate surface, not the host's console** (repo README and
`console/README.md` both state this; the host's own LiveView face is
§1.6 below). The W1 census classified it LIVE, deployed to the Muse
Space platform, **not** running on Texas; nothing in this re-read
contradicts that — no systemd unit or process on Texas serves it, and
its deploy path (§1.5) targets the Muse VM.

### 1.2 Components and sizes (re-measured at `1e8f4b3f`)

| File | Lines | Role |
|---|---:|---|
| `console/server/src/actions.ts` | 14,423 (census: 14,405) | All server actions: **133 `defineAction` exports** in one `Actions` object (counted at this head) |
| `console/server/src/schema.ts` | 998 | Drizzle SQLite schema: **33 tables** (listed in §1.3) |
| `console/server/src/logic.ts` | 469 | Pure read-model logic extracted from `actions.ts` (status derivation, aggregates, sparklines) |
| `console/server/src/logic.test.ts` | 482 | Regression suite for `logic.ts`; run by console-ci (`bun test server/src`) |
| `console/server/src/plane.ts` | 163 | The **only** Databend/JetStream client in the console (§1.4) |
| `console/client/src/App.tsx` | 16,746 | The entire React client: **26 views** in 5 nav groups (`NAV_GROUPS`, App.tsx:156), ~145 `api.*` call sites (counted) |
| `console/client/src/main.tsx` | 28 | React root mount on the platform's generated Space root element |
| `console/client/src/api.ts` | 20 | Typed RPC client; types imported **type-only** from `server/src/actions.ts` — no codegen |
| `console/client/src/theme.css`, `globals.d.ts` | — | Styling / ambient declarations |
| `console/drizzle/*.sql` | 33 migrations (0001–0033) | Space SQLite migrations |
| `console/drizzle-plane/0001_shell_prefs.sql` | 1 migration | Databend DDL for the one plane-native table (§1.4) |
| `console/registries/**` | 7 command manifests + index/pins | Vendored slash-command registries, served by `getVendoredRegistries` |
| `console/vendor/space-sdk.tgz` | binary | Vendored `@hatch/space-sdk`; sha512 pin + 283-file contents manifest (`console/vendor/PROVENANCE.md`) |
| `console/scripts/*.mjs` + `plane-smoke.ts` | 5 scripts | SDK verify/anchor checks, registry vendoring, plane smoke test |

Two files — `App.tsx` + `actions.ts` — are 31,169 of ~33.5k lines
(**93%**). The console migration is, in practice, two monoliths plus a
schema. Any plan that does not decompose by **action family** (§2.2)
rather than by file will fail; both monoliths are internally organised
by family, which is what makes a strangler decomposition possible.

### 1.3 Data model

`schema.ts` defines 33 SQLite tables. By family:

- **Board core:** `tasks`, `waves`, `thread_entries` (the thread:
  prompt / uplift / tool_call / update / reply / note / status /
  chain_genesis / lane_action / edit kinds), `deleted_tasks`.
- **Governance:** `approvals`, `budgets`, `decisions`, `evidence`,
  `probes`.
- **Event bus (SQLite-simulated, §1.4):** `bus_events`, `dead_letters`,
  `consumers`, `consumer_rules`, `transport_status`, `tool_status`,
  `tool_refresh_requests`.
- **External snapshots (recorded, not live):** `swarm_snapshots`,
  `swarm_links`, `substrate_links`, `substrate_events`,
  `lane_snapshots`, `ci_snapshots`.
- **Surfaces:** `dashboards`, `templates`, `subscriptions`,
  `search_filters`, `snapshots`, `slash_library`, `library_state`,
  `uplift_graphs`, `issue_trees`.
- **IDE shell:** `repo_trees`, `repo_files`, `terminal_requests`.

`thread_entries` carries an audit hash chain (`prevHash` / `entryHash`
columns, `initChain` / `verifyChain` / `exportReceipt` actions) — the
receipts discipline is a data-model feature, not a UI feature, and any
target must preserve it (§2.3).

The database itself is a platform file: `app.db` under
`~/workspace/ts-spaces/agent-tasks/` **on the Muse VM**, managed by
the Space platform (`console/AGENTS.md`). It is never part of the
repo→Space sync (§1.5) and never leaves the Muse VM under the current
deployment model. This is the single most important fact in this
design: **the board's data does not live in this repo, on Texas, or
anywhere the host can reach today.**

### 1.4 Data flow — where Databend and JetStream actually leg in

Almost nothing in the console touches the estate data plane:

- **SQLite is the real store.** Every action receives the platform
  context (`Ctx` from `@hatch/space-sdk`): `ctx.db<typeof schema>()`
  (the Drizzle/SQLite handle), `ctx.viewer` (the platform identity of
  the caller — e.g. actions that "speak AS the owner" read it,
  actions.ts `postReply` region), and `ctx.invalidateQueries(...)`,
  which is what produces the client's live push (§1.5). Remove the
  platform context and 131 of 133 actions have no store, no identity,
  and no invalidation channel.
- **The plane leg is exactly 2 of 133 actions.** `plane.ts` (163
  lines) implements `planeGetShellPrefs` / `planeSaveShellPrefs`,
  backing `getShellPrefs` / `saveShellPrefs` only: shell preferences
  (nav width, collapsed state, last view) in Databend
  (`omega_console.shell_prefs`, BendSQL HTTP API; env
  `DATABEND_HTTP_URL` / `DATABEND_USER` / `DATABEND_PASSWORD` — names
  only, per its header) plus a JetStream publish on
  `harness.events.console.shell.prefs.updated` (stream `HARNESS`)
  over a hand-rolled raw-socket core-NATS client (no NATS library
  dependency). Its header states the doctrine explicitly: this data
  "was never in the Space's SQLite store and this module never falls
  back to it". Failure is honest degradation (`plane: "live" | "down"`),
  never a silent local write.
- **The "event bus" is a simulation inside SQLite.** `bus_events`,
  `consumers`, `consumer_rules` and `dead_letters` are tables;
  `runConsumers` executes consumer rules in-process against rows.
  `recordTransportStatus` / `getTransportStatus` store **recorded
  snapshots** of a JetStream verification performed elsewhere — the
  console never connects to JetStream for the bus surface. The same
  pattern holds for Swarm, Substrate, lanes and CI: external systems
  are **written in as snapshots by Muse-side callers**
  (`recordSwarmSnapshot`, `recordCiSnapshot`, `recordLaneSnapshot`,
  `recordSubstrateEvent`), then read back. The console is a
  **recording surface**, not an integration surface — with the sole
  exception of `plane.ts`.

Client live updates (App.tsx `useLiveUpdates`, ~line 2697): the
platform push channel (`hatch:space:query-invalidated` postMessage,
origin-checked) promotes the view to "Live"; a 3 s polling fallback
(`POLL_INTERVAL_MS`), a 30 s watchdog and a 2-miss demotion rule keep
it honest. The push originates from `ctx.invalidateQueries` on the
server — i.e. **the liveness of the board is a platform feature**, not
something the console implements itself.

### 1.5 Build and deployment

From `console/README.md` (Deploy section) and `console/package.json`:

1. Develop in-repo; land via PR (green CI; the 5/5 convention).
   CI is `.github/workflows/console-ci.yml` (path-filtered on
   `console/**`: vendor-SDK verify → `bun install --frozen-lockfile`
   → `typecheck` → `build:server` → `bun test server/src`) plus
   `.github/workflows/console-sdk-anchor.yml` (base-branch-controlled
   `pull_request_target` check that a PR cannot swap the vendored SDK
   tarball against its own regenerated pins).
2. **SDK anchor check:** `scripts/verify-deploy-anchor.mjs` must prove
   the target Space tree's platform-issued SDK tarball sha512 equals
   the merged pin. Fail-closed; a mismatch stops the deploy.
3. **Sync** the merged `console/` tree over the Space source tree
   (`~/workspace/ts-spaces/agent-tasks/` on the Muse VM) — source
   files only; `app.db*` is never synced.
4. **Platform rebuild:** an `artifact.edit` deploy request naming the
   merge SHA; the Space platform rebuilds and re-publishes.
   `build:client` is platform-managed and **refuses to run outside
   the platform** (`console/README.md`, Develop section) — the client
   bundle cannot be built by hand, in CI, or on Texas.
5. Verify live through the Space's own actions; record the deployed
   SHA on the programme thread (Space task 14, per the README).

`console/AGENTS.md` adds the platform rule: build/audit/ship only
through the web-artifact tools; never hand-edit the built bundle under
`.space-build/`; never run sqlite against `app.db` directly.

### 1.6 The host's existing Phoenix/LiveView surface

`omega_host/` already ships a console face (router.ex, "Wave 6"
comment): four LiveViews under a `:console` live session —

| Route | Module | Lines |
|---|---|---:|
| `/console` | `OmegaHostWeb.ContinuumLive` | 160 |
| `/console/connections` | `OmegaHostWeb.ConnectionsLive` | 153 |
| `/console/harness` | `OmegaHostWeb.HarnessLive` | 318 |
| `/console/telemetry` | `OmegaHostWeb.TelemetryLive` | 98 |
| (shared) | `OmegaHostWeb.ConsoleComponents` | 85 |

backed by read models in `OmegaHost.Console` (193 lines), which "holds
no state of its own and bypasses nothing": every read goes through the
host's live surfaces (Harness reads, Ledger, Connections, Telemetry)
and every steering action is an `OmegaHost.Harness` operation. The
router comment states the current boundary in one sentence: *"The
Agent Tasks Space remains the programme's record; this face is the
product surface and is wired to nothing outside the host."*

Host legs the target can reuse, all present and live today:

- **Ledger:** `OmegaHost.Continuum.Ledger` (474 lines) — Databend over
  its HTTP query API, session role + database per request, password
  read from a file at call time (path via
  `OMEGA_DATABEND_PASSWORD_PATH`; value never logged). Database
  `kanbanos_bridge`. This is the established host pattern for SQL
  data — **`omega_host/mix.exs` has no Ecto dependency** (deps:
  phoenix 1.8, phoenix_live_view 1.2, bandit, gnat, rustler, jason,
  telemetry, gettext, dns_cluster). The W1 census's "Ecto-style
  schema" phrasing is therefore corrected here: the host pattern is
  hand-rolled HTTP-SQL modules in the Ledger shape, and this design
  follows it (§2.3, decision point DP6).
- **Flow:** `OmegaHost.Continuum.Flow` (248 lines) — a `gnat`
  GenServer publishing to JetStream stream `CONTINUUM_MACHINES`,
  ack-after-persist, publish failures loud to the caller.
- **Continuum machine / workpool / dispatch:** `Continuum.Machine`,
  `OmegaHost.Workpool` (371 lines), `OmegaHost.Dispatch` (838 lines),
  the Harness operation surface and its HITL relay, `EventCurrents`
  (W4 of the sota-cleanup programme) — the host already owns live
  equivalents of several things the console only records snapshots of
  (§2.2, families F5/F6).
- **Connector auth:** the `/connector` scope sits behind
  `OmegaHostWeb.Plugs.ConnectorAuth` (bearer token, file-resident on
  the server). The `/console` **browser scope has no auth plug** —
  standard session/CSRF plugs only — and the host binds loopback
  `:4000` on Texas. Both facts matter for §2.4 and DP2.

### 1.7 Who and what depends on the Console (the never-break set)

- **The owner.** The Agent Tasks Space (`agent-tasks`) is the live
  board: parent Task + one child per wave per programme, status lines
  leading with live state, read at a glance (programme conventions;
  `console/README.md` deploy step 5 records deployments on the Space
  itself).
- **Muse's own loop.** Coordinators write the board through the
  Space's actions as they work (`createtask` / `logupdate` at wave
  transitions and blockers, per the standing conventions), the
  `agent-tasks-sync` hook reconciles the Space against tracked items
  and programme state files on change, and **the owner's replies
  inside the Space are instructions with the same standing as chat**.
  The action surface is the API: Muse-side tooling reaches it
  through the Muse platform's artifact data tools, not through any
  HTTP endpoint this repo exposes.
- **The receipts chain.** `thread_entries`' hash chain
  (`initChain`/`verifyChain`/`exportReceipt`) is the board's audit
  evidence; a migration that loses chain continuity loses the
  receipts discipline the board exists to provide.

**Never-break rule for every tranche below:** the Space stays the
live, canonical board until a tranche's own acceptance tests prove
parity *and* (for the cutover tranche only) the owner decides DP1.
No tranche in §3 before T4 touches the Space's code, data, or deploy
path at all.

---

## 2. Target architecture

### 2.1 Shape

A **Board domain inside `omega_host`**, built exactly the way the
host's existing console face is built:

- `OmegaHost.Board` — the context/read-model module, in the shape of
  `OmegaHost.Console` (193 lines): holds no state of its own, returns
  `{:ok, value} | {:error, reason}`, never bypasses the legs below it.
- `OmegaHost.Board.Ledger` — Databend access in the
  `Continuum.Ledger` pattern (HTTP query API, session role/database,
  password from file at call time, value never logged). Board tables
  live in the existing `kanbanos_bridge` database with a `board_`
  prefix (no new database, no new credential surface).
- `OmegaHost.Board.Logic` — the port of `console/server/src/logic.ts`
  (pure functions; §2.2 F2). This is the semantic contract of the
  board: status derivation, aggregates, sparklines. It ports first
  and is pinned by the ported test suite before any UI exists.
- `OmegaHost.Board.Flow` — lifecycle events on the existing Flow leg
  (subjects `continuum.board.<entity>.<verb>` on stream
  `CONTINUUM_MACHINES`), ack-after-persist, replacing both the
  SQLite bus simulation (for board-originated events) and the
  `ctx.invalidateQueries` push (LiveView subscribes server-side;
  there is no client polling to port).
- **LiveViews** under the existing `:console` live session:
  `/console/board` (list + board views), `/console/board/:id`
  (task detail: thread, waves, receipts), with further views added
  per family tranche. Server-rendered; the 3 s poll / push-demotion
  machinery in `App.tsx` has no equivalent because LiveView *is* the
  push channel.
- **A JSON write API for Muse-side writers**, in the `/connector`
  scope's shape (behind `ConnectorAuth`): the actions Muse's loop
  calls today (`createtask`/`logupdate` equivalents) become host
  endpoints, so the coordinator write path survives the move. This is
  new host work (§2.3) and is deliberately scoped to the board-core
  family first.

The Space does not become a client of this. During the strangler the
two boards are **peers joined by a one-way mirror** (§3, T2), never a
distributed system: exactly one side is canonical at any moment, and
which side is canonical is a recorded decision (DP1), not an emergent
property.

### 2.2 Action-family mapping (133 actions)

Actions were grouped from the `Actions` object in
`server/src/actions.ts` (line 7822 onward at this head). Counts are
family assignments of the 133 counted actions; a family marked
*replace* is not ported — its host-native equivalent already exists
and the snapshot pattern dies with the SQLite store.

| # | Family (representative actions) | ~Actions | Target | New host work? |
|---|---|---:|---|---|
| F1 | Shell prefs (`getShellPrefs`, `saveShellPrefs`) | 2 | `Board.Ledger` + `Board.Flow` — semantics already plane-native in `plane.ts`; the host owns both legs (`Continuum.Ledger`, `Continuum.Flow`) | No — pattern port only |
| F2 | Board core: tasks, waves, thread (`listTasks`, `getTask`, `createTask`, `commissionTask`, `recordCommissionPickup`, `postReply`, `logUpdate`, `logToolCall`, `startToolCall`, `completeToolCall`, `heartbeatToolCall`, `setWaveStatus`, `setTaskStatus`, `addWave`, `setSlaLimit`, `renameTask`, `deleteTask`, `setUpliftedPrompt`, `recordEditEvent`, `listUserReplies`, `getRecentActivity`, …) | ~30 | `Board` context + `Board.Logic` + BoardLive views + JSON write API | **Yes** — the core build (§2.3) |
| F3 | Read models & analytics (`getTelemetry`, `getFleetHealth`, `getAnomalies`, `getSparklines`, `getDependencyGraph`, `diffFleet`, `getTaskAtTime`, `queryEntries`, `searchEntries`, saved filters, `getFleetDigest`/`recordDigest`, `minePatterns`, `generatePostmortem`/`recordPostmortem`, `getProgrammePack`, `runSelfAudit`, `simulateScenario`, `getVoiceBriefingScript`, `getStatusPage`, `getBridgeStatus`, `getSeatStats`, `getSloStatus`, `getAlertRouting`, `getConditionalAlerts`) | ~28 | Pure functions over Board tables in `Board.Logic`/`Board` + LiveView panels | Yes — mechanical, after F2 |
| F4 | Governance (`raiseApproval`, `listApprovals`, `resolveApproval`, `setBudget`, `getBudgets`, `acknowledgeBudgetTrip`, `recordDecision`, `listDecisions`, `attachEvidence`, `listEvidence`, `runVerification`, `runProbe`, `getProbeStatus`) | ~13 | `Board` context; approvals additionally map onto the Harness HITL relay pattern (`Harness.answer_gate` leg) for gate semantics | Yes — small |
| F5 | Event bus (`readEvents`, `getEventSchema`, `getBusStats`, `getBusHealth`, `registerConsumer`, `listConsumers`, `setConsumerEnabled`, `runConsumers`, `createConsumerRule`, `listConsumerRules`, `deleteConsumerRule`, `setConsumerRuleEnabled`, `getDeadLetters`, `retryDeadLetter`, `recordTransportStatus`, `getTransportStatus`, `recordToolStatus`, `getToolStatus`, `requestToolRefresh`, `dispatchLaneAction`) | ~20 | **Replace, don't port:** real equivalents are `Continuum.Flow` (JetStream), `EventCurrents`, host Telemetry and the Harness surface. The SQLite bus/consumer simulation and recorded-snapshot status actions are retired with the store | Yes — re-implementation against live legs, smaller than a port |
| F6 | External snapshots (`recordSwarmSnapshot`, `getSwarmStatus`, `linkTaskSwarm`, `unlinkTaskSwarm`, `listSwarmLinks`, `linkTaskSubstrate`, `unlinkTaskSubstrate`, `listSubstrateLinks`, `recordSubstrateEvent`, `getSubstrateEvents`, `recordLaneSnapshot`, `getLaneStatus`, `recordCiSnapshot`, `getCiStatus`) | ~14 | **Replace:** live read models in the `OmegaHost.Console` shape over Workpool / Connections / Telemetry / harness reads; the *link* rows (task↔swarm, task↔substrate) port to Board tables; the snapshot rows do not | Yes — read models exist as patterns; link tables small |
| F7 | IDE shell (`recordRepoTree`, `recordRepoFile`, `getRepoTree`, `getRepoFile`, `requestTerminalCommand`, `recordTerminalResult`, `listTerminalRequests`) | 7 | **No target proposed.** Record-only today (the client's own `TERMINAL_HONESTY_LINE`, App.tsx ~line 5373, states no real terminal backs it). Retire-on-proof recommended (DP4) | No (unless DP4 decides otherwise) |
| F8 | Data & audit admin (`exportSpaceData`, `backupSpaceData`, `listBackups`, `restoreBackup`, `initChain`, `verifyChain`, `exportReceipt`, `seedProgrammes` (a scrubbed no-op stub per `console/README.md`), `recordTrackerSync`) | ~9 | Hash chain ports to `Board.Ledger` as append-only rows (a better fit than SQLite: the chain becomes warehouse history); backup/restore becomes a Databend export/import pair; `seedProgrammes` dies with the store | Yes — chain port is on the F2 critical path; backup pair is small |
| F9 | Long tail (`saveDashboard`/`listDashboards`/`deleteDashboard`, templates, subscriptions + feed, `recordSlashLibrary`/`getSlashLibrary`, `getVendoredRegistries`, `recordUpliftGraph`/`getUpliftGraph`/`listUpliftSessions`, `recordPlannerAction`, `recordIssueTree`/`getIssueTree`, `getApiSurface`) | ~17 | Port per-subfamily only on a named consumer (the invocation-value test), else retire-on-proof at T8 | Case by case |

Client mapping, for completeness: App.tsx's 26 views collapse onto
the LiveViews of their family tranche (Programmes/Board/Fleet/
telemetry → F2/F3; Timeline/Anomalies/Dependencies/Patterns → F3/F5;
Approvals/Budgets/Decisions/Verify/Digest → F4/F3;
Dashboards/Templates/Commands/Uplift/IDE → F9/F7;
Health/Bus/Bridges/Subscriptions/Enterprise/Search/API → F5/F6/F3).
No view is ported before its family's server semantics are proven —
the client is a rendering of the actions, and porting renderings of
unproven semantics is how parity theatre happens.

### 2.3 New host work (the honest build list)

1. **Board DDL** — `board_tasks`, `board_waves`,
   `board_thread_entries` (with `prev_hash`/`entry_hash`), plus
   F4/F6-link tables in their tranches. Databend DDL files in the
   `console/drizzle-plane/` precedent shape, applied host-side.
2. **`OmegaHost.Board.Logic`** — port of `logic.ts` (469 lines) with
   its 482-line test suite ported to ExUnit *first* (the tests are
   the specification; F-74-era fixes are pinned in them).
3. **`OmegaHost.Board` + `Board.Ledger`** — context and data leg in
   the `Continuum.Ledger` pattern. No Ecto, no new dependency (DP6).
4. **BoardLive views** — list/board/detail for F2, panels per family.
5. **JSON write API** — board-core writes behind `ConnectorAuth`,
   shaped for the Muse-side callers that today call Space actions.
6. **Mirror bridge (transitional, Muse-side)** — extends the
   existing agent-tasks-sync reconciliation: Space → host one-way
   mirror from T2 until cutover; host → Space mirror only after DP1.
   This is Muse-side tooling, not host code, and it is deleted at T9.
7. **Data migration** — one-shot import of `app.db` content via the
   console's own `exportSpaceData` action output (never direct
   sqlite reads — `console/AGENTS.md` forbids them), preserving ids
   and the entry hash chain verbatim so `verifyChain` parity is
   checkable on the far side.
8. **Browser-scope auth for `/console/board`** — the existing
   `/console` session has no auth plug (§1.6). Board data is
   operational record; exposing it needs DP2's decision before T3
   makes the board useful to a human reader.

### 2.4 What can and cannot move to Texas — stated precisely

**Can move** (evidence: the host already runs these legs on Texas):
all server semantics (F1–F6, F8, and any F9 subfamily with a
consumer), the data itself (Databend is on Texas; the plane leg in
`plane.ts` already writes there from the Space runtime), the audit
chain, and a server-rendered board UI (the four existing LiveViews
prove the pattern on the same host).

**Cannot move** (platform constraints, each with its evidence):

1. **The Space surface itself.** The Space is hosted by Muse's
   platform: `space.json` declares a platform runtime
   (`platformVersion: 33`), the client bundle is built by the
   platform and `build:client` refuses elsewhere
   (`console/README.md`), and the SDK (`@hatch/space-sdk`) is a
   platform binary vendored under anchor checks. A Texas LiveView
   board is a **different surface in a browser**, not the Space in a
   new home. Anyone who "uses the Space" — the owner's glance inside
   Muse, in-Space replies — is using the platform, and that usage
   cannot be relocated by any change in this repo.
2. **The platform context.** `ctx.db`, `ctx.viewer`,
   `ctx.invalidateQueries` are supplied by the Space runtime. There
   is no Texas equivalent of `ctx.viewer` (platform identity of the
   owner in the Muse app); the host's only identity leg today is
   the connector bearer token. Owner-as-actor semantics (e.g.
   `postReply` speaking as the owner) do not survive the move
   unchanged — they become API-caller semantics (DP2).
3. **The push channel into the Muse app.** The board's "Live"
   state inside Muse comes from the platform's
   `hatch:space:query-invalidated` push. A Texas host cannot push
   into the Muse app; LiveView push works only for a browser
   connected to Texas directly.
4. **Muse-side action access.** Muse's loop reaches the board
   through the platform's artifact data tools aimed at the Space.
   After cutover, that path is replaced by the §2.1 JSON write API —
   which means Muse-side tooling (sync hook, coordinator habits)
   changes too. The migration is not repo-only, and §3 prices that in.
5. **`app.db` in place.** The live database file is platform-managed
   on the Muse VM. It can be *exported* (via `exportSpaceData`) and
   *imported* (§2.3.7); it cannot be *moved* — and until DP3 is
   decided, it cannot even be exported for this purpose.

**Cost of keeping what cannot move:** the Space remains a deployed
surface for as long as the owner wants an in-Muse board: every
console change keeps flowing through the §1.5 deploy path (PR →
anchor check → sync → platform rebuild), the vendored SDK anchor
discipline stays, and `console/**` CI stays. That cost is **not**
wasted by this migration — it is the price of the in-Muse surface,
and it is exactly why the end-state (DP5) is the owner's decision
rather than a design assumption.

---

## 3. Staged migration plan (strangler; one PR per tranche)

Rules for every tranche: (a) the Space is untouched and canonical
until T4, and T4 happens only on DP1; (b) each tranche is
independently shippable and independently revertible — reverting any
tranche before T4 means "the host board is behind", never "the board
is down"; (c) every tranche carries its parity check in the same PR;
(d) host gates (`mix test` + `cargo test` via the host CI) green, and
console-ci untouched-green for any tranche that reads console code.

### T1 — Board foundation + read-only mirror *(this is W7's first execution tranche)*

**Scope.** Host-side only. Board DDL for the F2 core tables
(`board_tasks`, `board_waves`, `board_thread_entries` incl. hash
columns) in `kanbanos_bridge`; `OmegaHost.Board.Logic` skeleton
carrying the status-derivation subset of `logic.ts`
(`deriveStatusFromWaveAggregate`, `parseWaveTransition`,
`parseTaskStatusOverride`); `OmegaHost.Board` read context +
`Board.Ledger`; one LiveView, `/console/board`, rendering the task
list and one task's detail **read-only** from a one-shot import;
the import itself as a `mix board.import` task consuming an
`exportSpaceData` payload file (produced Muse-side under DP3).

**Files (new unless noted).**
`omega_host/lib/omega_host/board.ex`,
`omega_host/lib/omega_host/board/logic.ex`,
`omega_host/lib/omega_host/board/ledger.ex`,
`omega_host/lib/omega_host_web/live/board_live.ex`,
`omega_host/lib/mix/tasks/board.import.ex`,
`omega_host/priv/board/ddl/0001_board_core.sql`,
`omega_host/test/board_logic_test.exs`,
`omega_host/test/board_parity_test.exs`,
one `live "/console/board"` + one `live "/console/board/:id"` line
in `omega_host/lib/omega_host_web/router.ex` (edit),
parity script `omega_host/priv/board/parity_check.md` (the recorded
procedure + results location).

**Acceptance tests.**
1. ExUnit port of the `logic.test.ts` cases covering the ported
   subset passes (same vectors, incl. the Wave 74.1 / PR #135
   follow-up pins).
2. Parity check, run against the imported snapshot and recorded in
   the PR: task count, per-task wave counts by status, and derived
   task status agree between `listTasks`/`getTask` semantics
   (computed from the export) and `Board` reads — **zero mismatches**,
   or every mismatch named with its cause.
3. `verifyChain` equivalence: the imported chain verifies under the
   ported check for every task whose chain verifies in the Space.
4. `/console/board` renders on the Texas loopback (capture in the PR
   description); host CI green; **no file under `console/` changes**.

**Rollback.** Revert the PR; `DROP` the three `board_*` tables
(additive DDL, nothing else references them). The Space never knew.

### T2 — Full logic port + write API + one-way mirror

**Scope.** `Board.Logic` completed (all of `logic.ts`);
`logic.test.ts` ported in full to ExUnit. Board-core **write path**
in the host behind `ConnectorAuth` (create task, add wave, set wave
status, log update, log tool call lifecycle, post reply — the F2
write subset). Muse-side mirror bridge: the agent-tasks-sync
reconciliation gains a Space → host leg (one-way; Space canonical),
so the host board stays current without any writer changing habits.

**Files.** `omega_host/lib/omega_host/board.ex` (writes),
`omega_host/lib/omega_host_web/controllers/board_controller.ex`,
router additions in the `/connector` scope,
`omega_host/test/board_logic_test.exs` (full port),
`omega_host/test/board_write_test.exs`; Muse-side: the sync-hook
mirror leg (outside this repo; named here so the tranche is not
repo-blind — its change lands with this tranche's PR description as
the coordination record).

**Acceptance tests.** Full ExUnit logic suite green; write-API
round-trip test (create → wave → status → derived status matches
`logic.ts` semantics on the same inputs); mirror parity: after a
sync cycle, the T1 parity check reports zero mismatches on live
data; a killed mirror (bridge stopped) degrades the host board to
stale-with-a-stamp, never to wrong.

**Rollback.** Disable the mirror leg (one flag in the sync hook);
revert the PR. Space canonical throughout — nothing to roll back
*to*, it never stopped being the board.

### T3 — LiveView parity for the board core

**Scope.** `/console/board` reaches feature parity for F2 as a
**reader's** board: task list with status lines and liveness badges
(the FEED DARK / STALLED derivations from `logic.ts`), board view,
task detail with thread, call groups and receipts, search over
entries (`queryEntries`/`searchEntries` semantics). Live updates via
Flow subscription (board events republished on write; the mirror
publishes on mirror-write). Browser auth per DP2 lands in this
tranche, before the board is worth reading.

**Files.** `omega_host/lib/omega_host_web/live/board_live.ex`
(grown), `omega_host/lib/omega_host_web/live/board_detail_live.ex`,
`omega_host/lib/omega_host_web/live/board_components.ex`,
auth plug per DP2 in `omega_host/lib/omega_host_web/router.ex`
(browser pipeline edit), `omega_host/test/board_live_test.exs`.

**Acceptance tests.** Side-by-side parity script: for a fixed set of
live tasks, status line, wave counts, liveness state and thread
rendering agree between Space and LiveView (recorded table in the
PR); LiveView test suite green; a mirror-write appears in an open
LiveView without reload (manual capture + Flow ack in the test).

**Rollback.** Revert the PR. The host board returns to T2's
read-only list; the Space is untouched.

### T4 — Write cutover (owner-gated on DP1)

Writers (coordinators, sync hook) switch to the host write API as
canonical; the mirror reverses (host → Space) so the in-Muse Space
becomes a **read-mostly mirror** of the host board. `postReply` from
the Space (owner replies) is the one write that must keep flowing
Space → host — it gets a dedicated reverse leg, because in-Space
replies are instructions (§1.7). Acceptance: one full programme
wave executed end-to-end on host-canonical writes with the Space
mirror at zero-parity-mismatch for 7 days; chain continuity verified
across the cutover seam. Rollback: flip canonical back (mirror
direction is a configuration, exercised in the acceptance run).

### T5 — Analytics/read-model family (F3)

Port F3's pure read models onto Board tables; LiveView panels for
Fleet, Telemetry, Timeline, Anomalies, Dependencies, Digest.
Acceptance per panel: parity table against the Space view on live
data. Rollback: revert; panels are additive.

### T6 — Bus family replaced (F5)

Delete the port target, not the function: bus health, transport
status and tool status become live read models over Flow /
EventCurrents / Telemetry in the `OmegaHost.Console` shape; consumer
rules are re-expressed as EventCurrents consumers or retired per
rule on invocation evidence. Acceptance: each replaced view names
its live leg and shows a live-vs-recorded comparison for one week
of board operation. Rollback: revert (the SQLite actions still
exist Space-side until T9).

### T7 — Snapshot families replaced (F6)

Swarm/Substrate/lane/CI snapshot *reads* become live read models
(Workpool, Connections, Telemetry); the *link* tables port to Board.
Acceptance: link parity (every Space link row present host-side);
snapshot actions stop being written (writers removed from the
Muse-side sync) with no view going dark. Rollback: resume snapshot
writes.

### T8 — Long tail, per subfamily (F9, and F7 if DP4 says port)

Each subfamily gets its own PR with the invocation-value test in its
description: named consumer, or retire-on-proof. Dashboards and
templates are the expected survivors; the planner/issue-tree pair
must name their consumer or retire.

### T9 — End-state (owner-gated on DP5)

Either (a) the Space is slimmed to a thin platform shim rendering
the host board's mirror (console code shrinks to the mirror's
needs), or (b) the Space is decommissioned as a board and kept only
as history, or (c) the Space stays as-is and the host board is the
satellite — the evidence from T4–T8 (which surface the owner
actually reads) decides. Data: final `app.db` export archived;
mirror bridge deleted. This tranche is a decision record plus the
chosen change, not a big-bang.

---

## 4. The honest remainder

**Cannot migrate** (from §2.4): the Space surface in the Muse app;
platform identity (`ctx.viewer`) and owner-as-actor semantics; the
platform push channel; the platform's artifact-data access path for
Muse-side callers; `app.db` in place. If DP5 lands on (c), the
"migration" honestly ends as: server semantics and data duplicated
host-side with the Space canonical — a real outcome this design
refuses to dress up as failure or as completion.

**Cost of keeping the remainder:** the §1.5 deploy path and SDK
anchor discipline persist for the Space's lifetime; console-ci
persists; any F-family retired host-side but alive Space-side (F7
under the DP4 default) keeps its TS maintenance cost (~7 actions +
IDE views in App.tsx). Priced in §5.

**What this design does not claim:** that the LiveView board will
feel like the React board (26 views of accumulated UX, sparklines,
hover cards, keyboard jumps — parity in §3 is *semantic* parity:
same data, same derivations; visual parity is T3+ polish, not an
acceptance gate), or that Databend row-per-action writes match
SQLite's local latency for the thread-append hot path — T2's
acceptance includes a write-latency measurement on the real plane,
and a bad number there is a design problem to surface, not to
absorb silently.

## 5. Effort / risk sizing (grounded in the counts above)

| Tranche | Size anchor | Effort | Risk | Main risk driver |
|---|---|---|---|---|
| T1 | `logic.ts` subset ≈150 of 469 lines + 3 tables + 1 LiveView in the 160-line ContinuumLive shape | **S–M** (days) | Low | Import correctness; mitigated by export-only access + chain parity check |
| T2 | `logic.ts` remainder ≈320 lines + 482-line test port + ~10 write actions (≈1.1k of actions.ts' 14,423) + mirror leg | **M** (1–2 weeks part-time) | Medium | Mirror consistency; mitigated by one-way-only + parity gate |
| T3 | App.tsx F2 views ≈4–5k of 16,746 lines re-rendered as LiveViews; DP2 auth | **M–L** | Medium | Semantic-vs-visual parity expectations; DP2 timing |
| T4 | No new surface; writer switch + mirror reversal + reply leg | **S** code, **L** consequence | **High** | Canonical flip on the live board; owner-gated, 7-day parity soak, rehearsed rollback |
| T5 | F3 ≈28 actions ≈3k lines of actions.ts, mostly pure | **M** | Low–Med | Volume, not coupling |
| T6 | F5 ≈20 actions **replaced**, not ported; live legs exist | **M** | Medium | Semantic drift between recorded and live status; one-week comparison required |
| T7 | F6 ≈14 actions replaced; link tables small | **S–M** | Low | Writer coordination Muse-side |
| T8 | F9 ≈17 actions, case by case | **S** each | Low | None structural; retirement proofs are the work |
| T9 | Decision + shim/decommission | **S–M** | Medium | Irreversibility of (b); owner's call |

Whole-programme anchor: the full console is 33.5k lines, but the
**board core that must move for the board to be the board is
~5k lines** (F2 server ≈3.2k + `logic.ts` 469 + F2 client views
≈1.5k-equivalent). The remaining ~28k is families that are replaced
(F5/F6), retired (F7), or ported only on a named consumer (F9) —
the honest shape of this migration is a **5k-line core move plus
disciplined retirements**, not a 33k-line port.

## 6. Owner decision points (HITL candidates)

| # | Decision | Recommended default |
|---|---|---|
| DP1 | **Canonical cutover (T4):** does the host board become the programme record of record, with the Space demoted to mirror? | **Not before T3 parity is proven on live data;** Space stays canonical through W7. Decide on T3's parity table, not on enthusiasm. |
| DP2 | **Exposure & identity for the Texas board:** the host binds loopback on a tailnet server and `/console` has no auth plug today. Options: tailnet-only + an auth plug reusing the connector token file; SSH-tunnel-only (no new auth); or no human access (API-only board). | **Tailnet-only + auth plug** (token-file pattern the host already uses), landing in T3 before the board is human-useful. Never a public listener. |
| DP3 | **Data export consent (T1):** exporting live `app.db` content (thread text = programme record) via `exportSpaceData` for import to Texas Databend. | **Yes, board-core tables only,** export via the console's own action (never direct sqlite), hash chain carried verbatim. |
| DP4 | **IDE shell family (F7):** port, or retire-on-proof? It is record-only; its own client states no real terminal backs it. | **Retire-on-proof at T8.** Revisit only if a named consumer appears. |
| DP5 | **Space end-state (T9):** thin shim, decommission-as-board, or stays-canonical. | **Decide at T9 on usage evidence** from T4–T8; no default taken now beyond "the Space is not touched before then". |
| DP6 | **Host data pattern:** follow the `Continuum.Ledger` hand-rolled HTTP-SQL pattern (no Ecto in `mix.exs` today), or add Ecto as a new host dependency for the Board domain? | **Ledger pattern, no new dependency** — superlean: the host's one data pattern stays the only one. |

---

*Record: W3 tranche 3 deliverable of programme
cosmo-superlean-deepening, implementing W1 design D5. Tranches 1–2
of W3 (dead Python out; eventstream-ts retirement) are separate PRs;
tranche 4's server plan is §3 T1–T3 of this document, executed from
W7 of this programme.*
