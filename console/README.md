# Cosmo Console (`console/`)

The TypeScript source of the **Cosmo** Space (formerly "Agent Tasks") —
the Agent Tasks Harness: programme threads, waves, tool-call receipts, the
event bus, planner, IDE shell and the rest of the Harness surfaces. This
workspace is the source of record for the Space from Wave 74 of the Harness
programme onward: changes are developed here, land through pull requests
(driver-computed 5/5 + green CI), and are then deployed to the Space.

## Vendored SDK pin

`@hatch/space-sdk` is vendored as `vendor/space-sdk.tgz`, a binary build
artifact whose bytes cannot be reviewed in a diff. Its expected sha512
is recorded as reviewed text in `vendor/space-sdk.sha512`, and every
file inside it is hashed in `vendor/space-sdk.contents.json` — also
reviewed text. console-ci runs `scripts/verify-vendor-sdk.mjs` before
install: the build fails unless the tarball, the pin file, the
`bun.lock` integrity hash and all 283 per-file manifest hashes agree.
Updating the SDK therefore requires updating the pin and the manifest
in the same change, so every changed file's new hash is visible in the
PR diff like any other reviewed value.

## Layout

- `client/` — React client (`src/main.tsx`, `src/App.tsx`, theme, api layer).
- `server/` — Space actions + Drizzle schema (`src/actions.ts`, `src/schema.ts`).
- `drizzle/` — SQL migrations for the Space database.
- `vendor/space-sdk.tgz` — the Hatch Space SDK, vendored so installs and CI
  work anywhere (the platform path `/opt/hatch/...` does not exist off the
  Muse VM). Pinned by `bun.lock`.
- `space.json` — the Space manifest (name "Cosmo", slug `agent-tasks`).

## Develop

```sh
bun install
bun run typecheck   # client + server tsc --noEmit
bun run build:server
```

`build:client` is platform-managed: the client bundle is built by the Space
runtime when the artifact is edited/deployed — it cannot be built by hand
(the build script refuses outside the platform). CI therefore runs
`typecheck` + `build:server` for `console/**` changes
(`.github/workflows/console-ci.yml`, path-filtered; the repo's Python gates
are untouched).

## Deploy (repo → Space) — Path B (ADR-4)

Path B is the Console React Restructure programme's build path for every
tranche from the pilot onward; direct source edits in the Space tree
(Path A) are not used by this programme. Every deploy follows the SOTA
build-lock discipline: take the Space build lock at your turn, name the
then-live version as the rollback in the deploy's first thread entry
BEFORE editing, take a named pre-build backup and record preservation
counts (tasks · waves · entries · saved filters), and after the build
reconcile post-build counts with explained deltas only. Rollback is
version restore of the previously-live named version (ADR-4 §4).

1. Merge the PR (standing gate law: green CI, review leg run, findings
   dispositioned, score recorded as achieved).
2. **SDK anchor check (required, enforced in code):** run
   `bun scripts/verify-deploy-anchor.mjs <target-space-tree-dir>`
   (the tree step 3 syncs over). The script fails closed unless the
   target tree's platform-issued `vendor/space-sdk.tgz` sha512 equals
   the merged tree's reviewed pin in `vendor/space-sdk.sha512`. If
   they differ, **stop**: the binary changed outside a platform
   re-export, which `vendor/PROVENANCE.md` forbids — the deploy does
   not proceed on a PR-authored tarball, however consistent its
   in-repo pins are.
3. Sync the merged `console/` tree over the Space source tree
   (`~/workspace/ts-spaces/agent-tasks/` on the Muse VM) with
   `bun scripts/sync-to-space.mjs <target-space-tree-dir>` — review the
   `--dry-run` manifest first. Source files only; the Space's data
   files (`app.db*`) are never part of the sync, and target-only files
   are left untouched.
4. Trigger the platform rebuild with an `artifact.edit` deploy request
   naming the merge SHA; the platform rebuilds and re-publishes the Space.
5. Verify live through the Space's own actions and record the deployed SHA
   on the programme thread (Space task 61).

Path B was first proven on Wave 74 itself — see the wave's completion
entry in the Space.

## Public-repo discipline

Source, tooling and docs only. No live operational data: no programme state
files, no thread contents, no tokens or secrets. The Wave 74 export scrubbed
the one place operational data was embedded in source: the `seedProgrammes`
one-time import (273 lines of real programme records — prompts, entries and
rulings) was replaced with a no-op stub that keeps the action's contract.
The live Space is unaffected: its database already holds the data and the
action was already a no-op there.

## Known platform adaptations (deployed Space)

The deployed agent-tasks Space's `package.json` and `bun.lock` are
platform-adapted forms of the files in this repo, rewritten by the platform
at install time: `@hatch/space-sdk` resolves via the platform path
(`file:/opt/hatch/…`) instead of the vendored tarball, `nanoid` comes from a
platform space-deps tarball, `zod` is pinned to 4.4.3 (repo: `^4.6.6`, with
the repo's `overrides` block absent), devDependencies and the
test/lint/format scripts are stripped, and the `packageManager` bun pin
reads 1.3.10 (repo: 1.4.4). These two files are expected to differ between
the repo and the deployed Space — known adaptations, not drift; a sync must
not port them in either direction. Every other source file is expected to be
byte-identical between the two trees, with
`RECONCILIATION-MANIFEST.sha256` as the oracle.

### Reconciliation notes (2027-01-03 import)

- The manifest regeneration in this import corrects entries that were stale
  in the previous manifest (57/65 matched the tree it travelled with; its
  `package.json`/`bun.lock` hashes matched neither the repo nor the deployed
  files). Every regenerated entry is the true sha256 of the file in this
  tree — `sha256sum -c RECONCILIATION-MANIFEST.sha256` is clean at 68/68.
- Migrations 0047/0048 record schema that is applied in the live Space
  database but has no typed Drizzle definition in `server/src/schema.ts`
  yet — the same is true of the deployed source, which this import mirrors
  byte-exact. Adding the typed definitions is follow-up work (for the
  lane-action envelope, PR #518 is the repo-first re-implementation); this
  import exists so the gap is visible and fixable in the repo at all.
- The `DATA-PLAN.md` deploy note dated 2027-01-02 cites merge SHA
  8f704158… because it records that day's platform rebuild. It is a
  historical record, imported verbatim — it does not describe the import PR.
