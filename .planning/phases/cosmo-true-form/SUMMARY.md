# Cosmo True Form — programme record

Commissioned 2026-12-24 by the owner: the host takes its true Cosmo
naming at full depth. Target scheme (decided in W1): directory
`cosmo_host/`, OTP app `:cosmo_host`, modules `CosmoHost` /
`CosmoHostWeb`, NIF crate `cosmo_native`. Historical record
(`.planning/**`, `.receipts/**`, CHANGELOG history, ADR titles) is
provenance and is NOT renamed.

## W1 — Census & rename map: COMPLETE

Priced work order, held Muse-side at
`~/workspace/programmes/cosmo-true-form/w1/` (four deliverables):

- `census.md` — tree/naming census @ `4fd7e876`: 1,694 tracked files;
  runtime naming concentrated in `omega_host/` (294 paths, 136+ module
  declarations: OmegaHost 107, OmegaHostWeb 29); host-proper conforms
  on no-TS/no-Python; bulk-in-Rust violated (NIF crate 82 LOC).
- `rename-map.md` — the priced rename inventory R1–R11 with blast
  radii and the PR slicing PR1–PR5 (each independently green; PR3 is
  the only production-moving PR and is coordinator-gated).
- `docs-gap.md` — documentation gap analysis for the rename window.
- `supercompute-explainer.md` — Quantum Rainforest / CognitiveOS
  explainer feeding the design-law record.

Leverage pass at W1: qua_gates_run ok (339 tests passed, cargo 1
passed), lead_brief / lead_doctor / lead_roster_status / ult_status
all answered.

## W2 — Rename execution (in progress)

- PR1 — Modules only (R3+R4+R6): `OmegaHost`→`CosmoHost`,
  `OmegaHostWeb`→`CosmoHostWeb`, `lib/omega_host/`→`lib/cosmo_host/`,
  `lib/omega_host_web/`→`lib/cosmo_host_web/`, test trees likewise,
  plus the Rustler init string (`Elixir.CosmoHost.Native`). Directory
  `omega_host/` and OTP app `:omega_host` deliberately unchanged in
  this PR. This programme record rides in PR1.
  LANDED: PR #221, merge commit `8310f074` (functional CI green;
  review headline 3/5, driver 0/5 round 2 — merged under the owner
  score-skip rule, no 5/5 claimed; the one substantive major, the
  stale tracked `.so`, was fixed in-PR; two further majors were
  refuted on evidence — a cited `lib_bak/` tree that does not exist
  and the stdlib-only forge runner).
- PR2 — NIF (R5): `native/omega_native/`→`native/cosmo_native/`,
  crate + `.so` rename, loader updates (incl. KeptTools cargo paths
  and host-ci working directory); native equivalence/dirty tests are
  the gate. LANDED: PR #223, merge commit `4290d5bf` (functional CI
  green; review headline 3/5, driver 3.5/5 — score-skip, no 5/5
  claimed; both findings dispositioned on evidence).
- PR3 — OTP app + directory (R1+R2+R11): `:omega_host`→`:cosmo_host`,
  `omega_host/`→`cosmo_host/`, config/app_dir/CI paths, session key
  and health app string. PREPARED AS A HELD DRAFT ONLY (W2 executor
  run, 2026-12-24) — production relaunch is coordinator-gated and has
  NOT been executed; production still serves from `omega_host/` on
  main. Deliberately unchanged even here: the connector token path
  `~/.omega-host/connector-token` (external file contract — the
  relaunch runbook must keep the token at that path) and priv/skills
  content (skills data).
  LANDED: PR #224, merge commit `98200e2c`; production relaunched
  from `cosmo_host/` and verified live (health 200, app
  `cosmo_host`) on 2026-12-24 under the coordinator-run gate.
- PR4 — Satellites (R8+R9): session-provider assembled logic
  `contracts/assembled-logic/OMEGA_PRIME.xml`→`COSMO.xml` (pure
  rename; content byte-identical, sha256
  `fda648d172d08276fe4d28093063e946c6f4bb72341639581ad38382689baf7f`
  still matches PROVENANCE.md and the generator's pinned hash) with
  its in-repo references updated (PROVENANCE.md, SEAT-CONTRACT.md,
  README.md, tools/generate_seat.py — the generated seat header now
  names the file actually read via `ASSEMBLED.name`). NOT renamed
  (provenance / external contract): the assembled file's own
  content (it describes the archived Python bot's source tree,
  incl. `prompts-assembled/OMEGA_PRIME.xml` and seat `OMEGA_PRIME`),
  PROVENANCE.md's source path at the pinned tag, and the
  `KSEAT_OMEGA_ROOT` external-root path in generate_seat.py /
  seat_contract_test.py (that root holds the original file under
  its original name). The live bridge loads its own vendored copy
  from a separate checkout and is untouched. Console registry:
  `console/registries/omega-prime/`→`console/registries/cosmo/`,
  index.json + commands.manifest.json project `omega-prime`→
  `cosmo` (manifest path likewise), pins.json key→`cosmo` and
  sourceRepo→`swcstudiospace/Cosmo` in pins/index/manifest (the
  GitHub repo was renamed; index/manifest are regenerated from
  pins, so all three stay consistent). NOT changed: pin
  registryPath `omega_prime/grokbot/plugin/commands` and
  pinnedCommit (address the archived Python tree at the pin),
  title `Omega Prime` (names that vendored source registry), and
  the `omega-prime-console/...` schema identifier strings (opaque,
  not validated against the project key — the server's vendored-
  registry zod schema takes `project` as a free string).
  REMAINDER (named, evidence in the PR): the console server's
  data-facing keys `omega-prime` — TOOL_REGISTRY toolKey
  (server/src/actions.ts), SLASH_LIBRARY_SOURCE_KEYS (actions.ts)
  and the SlashLibrarySource key union (server/src/schema.ts) —
  validate already-stored tool_status / slash_library records, so
  they stay stable in this PR; a stored slash_library snapshot's
  `omega-prime` source now misses the vendored-pin join
  (client vendoredPinFor matches on project) and renders the
  designed "no vendored pin in this build" note. Renaming those
  keys needs a coordinated stored-record migration, out of PR4
  scope.
- PR5 (docs & labels, R10): authored current-state docs rewritten
  to the new names — root README.md, AGENTS.md, CONTRIBUTING.md,
  SECURITY.md (host path `omega_host/` -> `cosmo_host/`),
  `cosmo_host/README.md` title OmegaHost -> CosmoHost, and
  `docs/README.md` (host path + the naming/provenance note: the
  rename of 2026-12-24 across PRs #221/#223/#224/#225 + PR5,
  why `.planning/`/`.receipts/`/CHANGELOG history/ADR titles keep
  omega-era names, and the `~/.omega-host/connector-token`
  external contract). CHANGELOG gained one Unreleased entry;
  its history is untouched. GitHub labels: none name omega
  (18 labels listed, no rename needed). Historical "Omega Prime"
  prose in kb/, docs/adr/, docs/substrate-leverage/,
  docs/omp-*.md, session-provider record files and
  console/registries/README.md is the archived-build record and
  was left as written. Skills content hits
  (cosmo_host/priv/skills/**) inventoried and left untouched —
  deepening programme surface, named remainder.

## W3 — Documentation rewrite (2026-12-24)

The system documentation set: eleven new docs under `docs/`
describing Cosmo as a system, each written against the tree at
`origin/main` (`66929317`) — census claims in them are recorded,
not receipted in this PR (see the unverified list at the end of
this section) — indexed from `docs/README.md`:

- `architecture.md`, `graph-phase-continuum.md` (machine as read
  in code: five states proposed/active/gated/held/landed, nine
  events — asserted in `machine_test.exs`, not re-run for this PR),
  `provider-in-reverse.md`, `session-provider.md`
  (summarises + links the component README/contracts; the Python
  transparency exception stated), `continuums-not-loops.md`.
- `quantum-rainforest.md` + `supercompute-integration.md` —
  GATED: deepening W5 was `pending` in
  `cosmo-superlean-deepening.state.json` at write time; both docs
  carry the prominent marker "Specified, not yet served — Cosmo
  consumes zero Quantum Rainforest content today."
- `operations.md` (Texas runbook: env.sh toolchain rule, health,
  stop-before-pull, relaunch/rollback, connector token contract,
  Realm pre-flight), `gates-and-receipts.md`, `skills-system.md`.
- `structured-output.md` — GATED: deepening W4 was `running` at
  write time; the doc names the pending state plainly.

No mermaid anywhere in the set; per-doc "Visual documentation
planned" notes name the W4 visual assets instead of linking files
that do not exist. Leverage pass at W3: qua_gates_run ok:true
(339 Elixir tests passed, cargo 1 passed), receipt Muse-side at
`~/workspace/programmes/cosmo-true-form/w3/qua_gates_run.json` —
that receipt lives outside this repo and is **not included in this
PR**, so it does not verify anything from the PR alone (PD-1).

Unverified from this PR alone (per PD-1 — re-run the cited
tests/commands before relying on any of these): the 115
`SKILL.json` / six-pack census, the 17-served-tools count, the
five-states/nine-events vocabulary (asserted in
`cosmo_host/test/continuum/machine_test.exs`), the connector
`token_path` in `cosmo_host/config/config.exs` and the
`ConnectorAuth` default, the absence of a dedicated
output-structurer module in `cosmo_host/lib` (asserted in
`docs/structured-output.md`), and the W3 `qua_gates_run` result above.

## W4 — Branded visual documentation (2026-12-24)

The nine rendered assets named by the W3 docs' "Visual documentation
planned" notes, produced as designed images in the `assets/banner.svg`
brand language (dark ground, teal-to-violet gradient, Inter) — no
mermaid anywhere (verified by grep over the changed docs: zero hits).
Each asset is committed as hand-authored SVG source plus a PNG render
(1600 px wide) under `docs/assets/`:

- `architecture.md` — `architecture-system-context` (system context
  render) + `architecture-host-modules` (host internal module map).
  The data-flow video remains planned for a later wave (W5 scope).
- `graph-phase-continuum.md` — `graph-phase-continuum-phase-graph`:
  five states, nine events, exactly as documented (LAND
  evidence-guarded; no held-to-landed edge exists and none is drawn).
  The state-movement video remains planned for a later wave.
- `provider-in-reverse.md` — `provider-in-reverse-seam`.
- `session-provider.md` — `session-provider-sequence`.
- `quantum-rainforest.md` — `quantum-rainforest-levels` (captioned in
  the image itself as a SPECIFICATION RENDER — specified, not yet
  served; level names shown only where documented: 01 and 21) +
  `quantum-rainforest-skill-anatomy` (SKILL.json exploded view, facts
  from `skills-system.md`). The doc's not-yet-served status header is
  unchanged.
- `operations.md` — `operations-texas-topology`.
- `gates-and-receipts.md` — `gates-and-receipts-pipeline`.

Render pipeline: SVGs hand-authored by a generator script; PNGs
rasterised on Texas with headless Chrome screenshots at the SVG's
native size (ImageMagick's SVG delegate, rsvg-convert, is not
installed on Texas; `magick` was attempted first and failed on the
missing delegate). Every PNG verified with `file` (PNG image data,
1600 px wide, 560-655 KB) and visually inspected. Link check: all 18
embedded image/SVG references in the changed docs resolve to
committed files (18 ok, 0 missing). `structured-output.md` has no W4
asset and is untouched; the docs' factual text and gating markers are
unchanged — only the placeholder notes were replaced.

Leverage pass at W4: qua_gates_run ok:true (mix_test exit 0, 339
passed; cargo_test exit 0, 1 passed), receipt Muse-side at
`~/workspace/programmes/cosmo-true-form/w4/qua_gates_run.json` — that
receipt lives outside this repo and is **not included in this PR**,
so it does not verify anything from the PR alone (PD-1).

Remainders: the two videos (architecture data-flow, continuum state
movement) are W5 scope and remain planned; the docs say so where the
placeholder notes stood.

## W5 — Motion documentation (Blender videos) (2026-12-24)

The two videos the W3/W4 docs carried as "remains planned for a
later wave", produced with Blender 5.0.1 (EEVEE) on Texas from
committed Python scene scripts, in the W4 stills' brand language
(dark ground #0b0e13, panel #161d27, teal #2dd4bf → violet #8b5cf6,
Inter) so motion and stills read as one set:

- `docs/architecture.md` — `docs/assets/architecture-data-flow.mp4`:
  a request's journey (Muse session → Session Provider / bridge
  seam → CosmoHost dispatch → a kept tool executes → result
  returns), with the parallel write path (ledger record to
  Databend, flow event on JetStream). 1920×1080, 24 fps, H.264,
  25 s, no audio, 535,150 bytes. Scene script:
  `docs/assets/video-src/architecture-data-flow.py`.
- `docs/graph-phase-continuum.md` —
  `docs/assets/graph-phase-continuum-state-movement.mp4`: the
  continuum stays static; one work-item token's state moves
  proposed → active → gated → (GATE_APPROVE) → active →
  held → (RESUME, recorded origin) → active → landed, each
  event label appearing as its transition fires; only documented
  states/events are used. 1920×1080, 24 fps, H.264, 27 s, no
  audio, 349,974 bytes. Scene script:
  `docs/assets/video-src/graph-phase-continuum-state-movement.py`.

Production notes: this Texas Blender 5.0.1 build exposes no
FFMPEG image format, so the scene scripts render PNG frame
sequences and the MP4s are encoded with system ffmpeg (libx264,
CRF 23, yuv420p). Embedding follows GitHub's rendering: the W4
still is the poster image linking to the MP4 file, with a caption
naming duration/format; the docs' factual text and gating markers
are unchanged and no "remains planned" note survives in either doc
(verified by grep). Each MP4 was verified with ffprobe (codec
h264, 1920×1080, 24 fps, durations 25.000 s and 27.000 s) and by
visual spot-check of extracted frames (intro / mid-journey /
closing for the data-flow video; ACTIVATE transit / held dwell /
landed summary for the continuum video — all legible, on-palette,
no black or garbled frames).

Leverage pass at W5: qua_gates_run ok:true (mix_test exit 0, 339
passed; cargo_test exit 0, 1 passed), receipt Muse-side at
`~/workspace/programmes/cosmo-true-form/w5/qua_gates_run.json` —
that receipt lives outside this repo and is **not included in this
PR**, so it does not verify anything from the PR alone (PD-1).
Master copies of both MP4s are also kept Muse-side at
`~/workspace/media/` (md5-verified identical to the committed
files).

Remainders: none for the true-form visual set — with W5, every
asset on the W1 docs-gap visual list that the landed docs call
for has been produced. No production relaunch (docs/assets only).


## W6 — Verification & production safety (2026-12-24)

Final-tree production gate executed: code delta 98200e2c..6ccf56e9
inside `cosmo_host/` is one README line only (no host-code changes).
Production stopped before pull (beam + wrapper killed, port 4000
closed, curl exit 7), main checkout fast-forwarded to 6ccf56e9
(tracked tree clean; untracked `.gsd/`/`.swarm/`/`.wt/` and the
`omega_host/` build-residue dir — zero tracked files — as expected),
`mix deps.get` exit 0, `mix compile` exit 0, relaunched via
`nohup mix phx.server > /tmp/cosmo-prod.log 2>&1 &`. Verified:
`GET /health` 200 `{"app":"cosmo_host","native":"loaded",
"status":"ok","version":"0.1.0"}`; beam cwd
`/home/administrator/src/repos/Cosmo/cosmo_host`; log shows
continuum flow connected (JetStream CONTINUUM_MACHINES) and
CosmoHostWeb.Endpoint at 127.0.0.1:4000. No rollback needed.
Production is NOT relaunched for this PR (docs/config only).

Gates on the final tree (this worktree): `mix test` exit 0,
339 passed; `cargo test` exit 0, 1 passed; connector
`qua_gates_run` ok:true (same counts). Leverage sweep post-relaunch:
lead_doctor all legs ok (reconciler "no report yet this boot" —
fresh-boot state); lead_brief ok (capacity P-1 standing state:
all plans allowlisted:false); lead_roster_status 5 connections;
lead_receipt_check with no ref returns valid:false ("evidence ref
does not resolve") — its no-arg behaviour, recorded as observed;
ult_status service_reachable true, pendingCount 1 (baseline).
Receipts Muse-side at `~/workspace/programmes/cosmo-true-form/w6/`
— outside this repo, not included in this PR (PD-1).

Docs/asset audit on final main: docs/README.md 19 links, 0 missing;
16 docs/*.md, 76 embedded/local references, 1 unresolved — the
legacy `docs/omp-sandbox-engine.md` link to the long-deleted
`agent-loop.md`, fixed in this PR (link dropped, name kept as code).
Zero mermaid in docs/. Gated docs still carry their markers and the
markers are still true: deepening state file read 2026-12-24 shows
W4 `running`, W5 `pending` — neither has landed; the QR /
structured-output doc rewrites remain a WZ remainder.

Naming sweep on final main (`git grep` for omega_host / OmegaHost /
OMEGA_PRIME / omega_native / OmegaHostWeb, excluding .planning and
.receipts): 58 hits, all on the recorded remainder list — CHANGELOG
rename entry + history (16), docs/README provenance note (4),
legacy historical prose incl. OMEGA_PRIME_* env names of the
archived Python build (docs/omp-sandbox-engine.md 15,
docs/omp-cli-agent-herdr.md 1, kb/docs 2), skills content (6,
deepening surface), spike evidence JSONs (3), session-provider
provenance/external-root set (7), skills.ex historical comment (1).
One new finding: root `.gitignore` still carried the stale
`omega_host/native/**/target/` pattern — fixed in this PR
(`cosmo_host/.gitignore` already covers the live path; the root
pattern is updated to match). Root README tool-surface line fixed
in this PR: "closed surface of fourteen tools" -> the verified
framing, 77 tools presented / 17 served.

Remainders carried to WZ: console stored-record keys migration
(actions.ts/schema.ts "omega-prime" keys); 18 priv/skills omega-era
files (deepening surface); QR/structured-output doc rewrites owed
when deepening W5/W4 land.

## WZ — Close-out (2026-12-24)

- This PR: REMAINDERS.md register (R-TF-1..R-TF-7) added beside this
  record; ROADMAP.md and STATE.md mark the cosmo-true-form phase
  COMPLETE; this SUMMARY gains the WZ completion record.
- Plane materialisation: workspace `swcstudiospace`, project COSMO —
  a new Task for this programme with W1..W6 + WZ as Sub-Issues, all
  set to Done (identifiers in the Muse-side close-out report).
- Housekeeping: merged true-form worktrees removed on Texas (evidence
  in the Muse-side close-out report); production verified healthy
  after housekeeping.
- Close-out report Muse-side at
  `~/workspace/programmes/cosmo-true-form/close-out.md`, with the WZ
  step receipts in `~/workspace/programmes/cosmo-true-form/wz/`.
- Honest score record for the programme: PR1/PR2 merged score-skip on
  green CI (no 5/5 claimed); PR3 genuine 5/5; PR4/PR5/#227/#228/#229/
  #230 genuine 5/5. This WZ PR merges on fully green CI under
  score-skip unless a genuine 5/5 is posted.

**Cosmo True Form: COMPLETE (2026-12-24).**
