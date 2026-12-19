# Vendored SDK provenance

`space-sdk.tgz` is `@hatch/space-sdk` **0.21.1** (per its bundled
`package.json`), the Muse platform's own SDK for Spaces.

**Origin:** the platform-issued copy scaffolded into the Agent Tasks
Space (`agent-tasks`), exported into this repo with the rest of the
console tree in Wave 74. It was not built in this repo and is never
edited or rebuilt here.

**Replacement rule:** the tarball is only ever replaced by
re-exporting a platform-issued Space tree after a platform SDK update
— never by hand-authoring or patching the binary. A PR that changes
`space-sdk.tgz` must say, in its description, which platform export it
came from.

**Trust chain:** the in-repo checks (`space-sdk.sha512`,
`space-sdk.contents.json`, `bun.lock`, verified by
`scripts/verify-vendor-sdk.mjs` in CI) prove only that the tarball,
the pins and the manifest agree with each other — every one of them
lives in the same PR as the tarball, so on their own they bind
nothing (PR #135 review F-3). The binding anchors sit outside the
PR under test:

- **CI anchor:** `console-ci.yml` runs `scripts/verify-sdk-anchor.mjs`
  before install, with the pin read from the PR's base commit. A PR
  that swaps the tarball and regenerates every in-repo pin still
  fails there, before any of the tarball's code executes.
- **Gate anchor:** `.github/workflows/console-sdk-anchor.yml` runs
  under `pull_request_target`, so the workflow, the script and the
  pins all come from the base branch; the PR's tarball is hashed as
  data and never executed.
- **Deploy anchor:** the deploy step in `console/README.md` — before
  the merged tree is synced to the live Space, the tarball's sha512
  must equal the platform-issued copy in the target Space tree. A
  tarball that only exists in a PR — however consistent its pins —
  fails that check and stops the deploy.

**Updating the SDK (two-phase, pin first):** because the CI anchor
compares against the pin recorded on the base branch, a tarball
change cannot anchor itself. Land the new pin first: a PR that adds
`vendor/space-sdk.pending.sha512` (the new build's sha512, as
reviewed text) and names the platform export it came from — no
tarball change, nothing new executes. Once that is on the base
branch, the tarball PR replaces `space-sdk.tgz` to match the pending
pin, promotes it to `vendor/space-sdk.sha512`, regenerates
`space-sdk.contents.json` and `bun.lock`, and removes the pending
file; the anchor accepts a tarball matching the base branch's
current **or** pending pin, so the second PR passes only because
the first one landed.

**Version numbers do not identify builds:** the platform republishes
the SDK under the same version. Measured 2026-12-19: the platform's
current `0.21.1` tarball differs from the copy vendored here — also
`0.21.1`, exported in Wave 74 — in 9 files, with 3 more added (274
of 283 manifest files identical). The vendored copy is therefore
stale relative to the platform, the deploy anchor would stop a
deploy of this tree today, and refreshing it is a platform
re-export through the two-phase procedure above — not a hand edit.
Hashes, never versions, are the identity an anchor compares.
