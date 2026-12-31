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
`scripts/verify-vendor-sdk.mjs` in CI) prove the tarball, the pins and
the manifest agree with each other. The external anchor is the deploy
step in `console/README.md`, enforced in code by
`scripts/verify-deploy-anchor.mjs`: before the merged tree is synced
to the live Space, that script must pass — the tarball's sha512 must
equal the platform-issued copy already in the target Space tree. A
tarball that only exists in a PR — however consistent its pins —
fails that check and stops the deploy.
