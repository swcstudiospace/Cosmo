# Cosmo Superlean Deepening — programme record

Commissioned 2026-12-24 by the owner (design law: the Super Intelligence
is a superlean rewrite — skills carry no `omega-` prefix and are
structured as SKILL.json, XML-tagged). Census and design: W1 below.
Coordination: the sibling cosmo-sota-cleanup merge train lands first on
overlaps; every wave here rebases on current main at its start and
again before opening its PR.

## W1 — Census & design: COMPLETE

Three censuses over Texas main @ `753f2d0e` (language census,
skills/hook census, Quantum Rainforest + cloned-agents census):

- Skills: 111 manifest entries, all sha256-verified, **zero**
  SKILL.json-shaped (108 `.md`, 2 `.xml`, 1 `.yaml`; only 51/111 with
  any XML-tagged body). 22 names carry the `omega-` prefix (23 ids).
  Bare-name collisions exist (`omega-commands` ×2, `omega-prime` ×2);
  ids (`<pack>/<name>`) are the unique key. **No manifest generator
  existed in-repo.** Serving: `skill_read` → `KeptTools.dispatch` →
  `OmegaHost.Skills.read`, app-priv root only, live sha256
  verification; the host never reads Muse-side custom-skills.
- Structured-output hook absent (17/17 tool outputs are plain Jason
  JSON); the only XML machinery structures dispatch *inputs*. The
  xmerl non-ASCII crash in `OmegaHost.Dispatch.canonicalize/1` was
  pinned (exit, not exception; any codepoint >127) — W4 fixes it
  before building the hook on the same machinery.
- Host proper: zero Python, but only 82 lines of Rust vs 24,229 of
  Elixir — the "bulk in Rust" gap is W6/W7. TypeScript lives outside
  the host proper (Console 33k lines, eventstream-ts consumer-less,
  omp-sandbox) — W3. Quantum Rainforest: the term appears nowhere in
  the repo; a narrow CognitiveOS slice exists against a SPEC 1.0.0
  that exists nowhere — W5 authors the full spec as JSON/XML-tagged
  data. Cloned agents (Omp, Evot, Hermes, Prime-Agent) all found on
  Texas with a 19-row porting table — W6.

Wave designs W2–W7 + close-out, with decisions D1–D5 taken on
defaults, are recorded in the programme design (W1 design §2).

## W2 — Skills fixed: COMPLETE (this PR)

All 111 carried skills converted to the SKILL.json shape and the
`omega-` prefix dropped, per the design law.

- **Manifest generator (new):** `mix skills.build`
  (`omega_host/lib/mix/tasks/skills.build.ex`) scans
  `priv/skills/**/SKILL.json`, derives each entry's id/name/pack/path
  from the tree, computes sha256/bytes, refuses duplicate ids or a
  directory/id disagreement, and writes `manifest.json` in its
  established shape (carry_version 2.0.0). Deterministic: two
  consecutive runs over the converted tree produce byte-identical
  manifests (verified). The manifest is never hand-edited again.
- **Auxiliary files:** non-`SKILL.json` files under `priv/skills/**`
  (e.g. `prime-agent/*/references/*.md`, `redteam/GRAMMAR.md`,
  `gotxcot-uplift/xml-roots.md`, `trackplan-dispatch/prompt-template.md`)
  are outside the sha256-verified manifest carry (115 entries cover
  `SKILL.json` only); `mix skills.build` and the carried-tree test
  validate that body links to them resolve inside the skills tree,
  but their bytes are not hashed by the manifest.
- **Conversion:** every entry now lives at
  `priv/skills/<pack>/<name>/SKILL.json` in the exemplar shape
  (schema_version, name, description, id, pack, frontmatter fields
  such as bots/gates, body of XML-tagged sections, provenance with
  the source path/format/sha256, referenced_files, links).
  Conversion was converter-asserted line-lossless at conversion
  time (not re-verifiable from the carried tree alone, since the
  sources were deleted in the same change; each file's
  `provenance.source_sha256`/`source_bytes` record the source it
  was converted from): frontmatter became JSON fields,
  existing `<skill>`/`<command>` wrappers were unwrapped into
  sections, Markdown bodies were sectioned on their level-2 headings
  with every non-blank source line preserved in order (asserted per
  skill by the converter); the two native-XML prompts and the roster
  YAML are carried verbatim as a single content section (the roster's
  parsed fields are also in `metadata`). The carried-tree test
  asserts section wrapping, unique ids, manifest count/carry_version
  agreement (115 at this head: the 111 W2 conversions plus the 4
  capability-pack skills landed by #204; the test no longer pins the
  exact total), exact
  `/omega-<name>` command bodies, and resolvable referenced_files —
  it does not re-prove losslessness against deleted sources. 13 files had
  YAML-invalid frontmatter (plain descriptions containing `: `);
  a tolerant fallback parser handled them — no skill was left
  unconverted and none was mangled.
- **De-prefixing:** 23 entries renamed (22 distinct names; the
  `bot-00-omega-prime` prompt id contains the prefix mid-name).
  Content self-references were updated with the names (frontmatter
  `name:`, `<skill name=>`/`<command name=>` attributes, `/omega-…`
  command references to carried skills, `skill:omega-…` telemetry
  keys, `bot-00-omega-prime` seat references). Server-side command
  names were NOT renamed: commands-pack bodies still call
  `/omega-<name>` on the `omega-prime` MCP server, and descriptions
  now match that executable form. Legacy ids (`core/omega-prime`,
  `commands/omega-audit`, `prompts/bot-00-omega-prime`,
  `roster/omega-prime`) resolve via `OmegaHost.Skills.canonical_id/1`
  in `find_entry/2`; `Learning.record_skill_invocation/2` records the
  served entry's current name for non-twins (no prefix rewriting) and
  the pack-scoped id (`skill:<pack>/<name>`) for bare-name twins (the
  seven core/commands twins and `commands`), so core doctrine and the
  commands stub never merge — episode-join consumers key twin rows by
  pack-scoped id, not bare name.
  Prompt assembly is `OmegaHost.Skills.assembled_prompt/0`
  (core-directives prepended to bot-00-prime, unwrapped from
  `body.content`), superseding `prompts-assembled/OMEGA_PRIME.xml`;
  roster consumers use `OmegaHost.Skills.roster/0` (seat restored to
  `bot-00-omega-prime`, structured tools extracted). Remaining `omega-` strings in content are (a) provenance
  `converted_from` source paths, kept deliberately, and (b) archival
  prose about the retired Python bot's own command set
  (`/omega-onboard`, `/omega-python`, the `omega-ci` runner label) —
  not carried skill names, left as historical record.
- **Collisions:** after de-prefixing, 9 bare names exist in two packs
  each (commands, prime, desk-bootstrap, desk-doctor, desk-gateway,
  lead-pack, security-secrets-handling, security-supply-chain,
  verification-receipts — the commands/core desk twins). Resolved by
  pack-scoped ids: all 111 ids are globally unique (asserted by the
  converter and by `mix skills.build`); bare-name resolution for the
  seven core/commands twins sends both the bare form and the legacy
  `omega-` form to the core entry (same canonical name, core-first —
  never the commands-pack stub, reachable only by its explicit
  `commands/<name>` id), while `commands` and `prime` (collisions
  before de-prefixing too) remain id-only.
- **Serving:** `OmegaHost.Skills.read` is format-agnostic (bytes +
  manifest hash), so the reader change is documentation-level: the
  moduledoc and resolution comments now describe the SKILL.json
  layout and new ids, and the `skill_read` error example names
  `commands/audit`. `skill_read` serves converted skills by the new
  ids with live sha256 verification intact — proven end-to-end in
  the host suite (`bounded_surface_test.exs` pins `commands/audit` at its
  manifest entry in `priv/skills/manifest.json`:
  sha256 `e8b1f808b0392350f357a2f2669ab37e85968f948f0fd93d0583b6836cad6d63`, 1034 bytes, `sha256_verified == true`;
  a new `skills_test.exs` test decodes a served SKILL.json and
  asserts its XML-tagged section structure).
- **Pinned tests updated** (the pins encode the old names by design
  of this change): `skills_test.exs` (`core/omega-prime` →
  `core/prime`) and `bounded_surface_test.exs` (`commands/audit` id,
  path, sha256, bytes). No other test was touched; no test weakened.
- **Gates (worktree, Texas):** `mix test` exit 0 — 255 passed (suite grew across review rounds: manifest/SKILL.json agreement, legacy-id resolution, generator refusal cases);
  `cargo test` (native/omega_native) exit 0 — 1 passed.
- **Production is NOT relaunched in this wave.** The converted tree
  reaches production only through the normal post-merge relaunch
  step, which is separate from this PR.

## W3 tranche 3 — Console migration design: COMPLETE (docs-only)

The Console migration design required by W1 design D5 is recorded in
[W3-CONSOLE-MIGRATION-DESIGN.md](W3-CONSOLE-MIGRATION-DESIGN.md)
(this folder): what the Console is today (133 actions, 33 SQLite
tables, 2 of 133 actions touching the data plane), the Phoenix
LiveView target inside `omega_host` (Board domain in the
`Continuum.Ledger` pattern — no Ecto), the strangler plan T1–T9
(T1 = W7 tranche 1), the cannot-migrate list (the Space surface,
`ctx.viewer` identity, the platform push channel, `app.db` in place),
and owner decision points DP1–DP6 with recommended defaults. No
console or host code changed in this tranche.

## Phase 227 dispositions (2026-12-28)

Against `main` `62fb624c`; full census: `.planning/phases/227-code-quality-census/227-SUMMARY.md`.

- CQ227-27 W2: companion files of skills are not hashed by the manifest: **refused** — by design: `skill_read` serves only manifest (SKILL.json) entries; the generator and tests check that links resolve.
- CQ227-28 W2-W4: 'production not relaunched' (unrun verification): **fixed** — superseded by later releases; the live release is d2747e4d7b05 and `/health` answers ok with native loaded.
- CQ227-29 W5, W6, W7 (and console T2/T3) pending: **open** — planned v26 work: phases 224, 225, 226.
