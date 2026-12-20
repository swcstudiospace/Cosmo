# Omega Prime Console (`console/`)

The TypeScript source of the **Omega Prime** Space (formerly "Agent Tasks") —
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

That in-repo agreement proves consistency, not origin: the tarball
and every pin live in the same PR, so a PR that swaps the tarball
could regenerate them all. The binding checks read their pin from
outside the PR — console-ci's anchor step and the base-controlled
`console-sdk-anchor` workflow both run `scripts/verify-sdk-anchor.mjs`
against the pin recorded on the base branch, before install and at
the merge gate respectively, and the deploy step below compares the
tarball against the platform-issued copy. Updating the SDK is
therefore a two-phase change (pin first, then the tarball that
matches it) — the full trust chain and procedure are in
`vendor/PROVENANCE.md`.

## Layout

- `client/` — React client (`src/main.tsx`, `src/App.tsx`, theme, api layer).
- `server/` — Space actions + Drizzle schema (`src/actions.ts`, `src/schema.ts`).
- `drizzle/` — SQL migrations for the Space database.
- `vendor/space-sdk.tgz` — the Hatch Space SDK, vendored so installs and CI
  work anywhere (the platform path `/opt/hatch/...` does not exist off the
  Muse VM). Pinned by `bun.lock`.
- `space.json` — the Space manifest (name "Omega Prime", slug `agent-tasks`).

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

## Deploy (repo → Space)

1. Merge the PR (5/5 + green CI).
2. **SDK anchor check (required):** the merged tree's
   `vendor/space-sdk.tgz` sha512 must equal the platform-issued copy
   in the target Space tree. That copy lives outside this repo, so
   nothing in the repo or its CI can verify it from a PR — the check
   is a deploy-time measurement, made against the platform copy as
   it stands when the deploy runs and recorded on the programme
   thread. The platform republishes builds under the same version
   number, so equality is a fact about the moment, never a property
   a PR can carry with it. If they differ, **stop**: the binary
   changed outside a platform re-export, which
   `vendor/PROVENANCE.md` forbids — the deploy does not proceed on a
   PR-authored tarball, however consistent its in-repo pins are.
3. Sync the merged `console/` tree over the Space source tree
   (`~/workspace/ts-spaces/agent-tasks/` on the Muse VM): the repo
   tree — sources and the vendored tarball alike — is copied over
   the Space's source tree. The Space's data files (`app.db*`) are
   never read, copied or overwritten by the sync, and no Space data
   flows back into the repo: the sync moves code one way, repo →
   Space, and leaves the live database exactly as it stands.
4. Trigger the platform rebuild with an `artifact.edit` deploy request
   naming the merge SHA; the platform rebuilds and re-publishes the Space.
5. Verify live through the Space's own actions and record the deployed SHA
   on the programme thread (Space task 14).

Proven on Wave 74 itself — see the wave's completion entry in the Space.

## Public-repo discipline

Source, tooling and docs only. No live operational data: no programme state
files, no thread contents, no tokens or secrets. The Wave 74 export scrubbed
the one place operational data was embedded in source: the `seedProgrammes`
one-time import (273 lines of real programme records — prompts, entries and
rulings) was replaced with a stub that imports nothing and writes nothing —
it keeps the action's contract by reporting `seeded: false` with the
current task count. The live Space is unaffected: its database already
holds the data, and the stub changes nothing there either.
