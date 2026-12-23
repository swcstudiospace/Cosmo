# Retired infrastructure — omega-ci runner pool and Pulsar deploy

This note replaces the retired operating manuals (`docs/ci-runners.md`,
`docs/ci-runners-repo-setup.md`) so the retirement is documented in the
living tree, not only in `CHANGELOG.md` and `.receipts/`.

## What was retired, and when

- **The `omega_prime/` Python package was shelved on 2026-12-23**
  (archive branch `archive/python-build-final`, tag
  `python-build-final-2026-12-23`). It is not in this tree:
  `git ls-tree -r --name-only HEAD | grep -c '^omega_prime/'` is 0.
  That removal took with it `omega_prime/ci_runners/` and
  `omega_prime/tests/ci_runners/` (including `test_smoke_workflow.py`,
  `test_desktop_toolchain.py`, `test_desktop_image.py` and
  `test_desktop_entrypoint.py`) — those tests have not existed in this
  tree since the shelving, and no CI job runs them.
- **The self-hosted omega-ci runner pool was retired on 2026-12-24**
  by the estate CI flip to GitHub-hosted runners (see the header of
  `.github/workflows/host-ci.yml`). Every workflow job in this repo
  runs on `ubuntu-latest` / `ubuntu-24.04`; no job requests the
  `omega-ci` label. The autoscaler service is disabled and inactive on
  the estate server, and the repo has no self-hosted runners
  registered. The deploy artefacts that only served the pool
  (`deploy/ci-runner-desktop/`, `deploy/ci-runner-controller/`,
  `.github/workflows/omega-ci-smoke.yml`) were therefore dead
  definitions of a pool that can no longer be rebuilt because its
  payload (`omega_prime/`) is archived — they are recalled from the
  archive tag above if ever needed, not kept as living files.
- **The Pulsar deployment (`deploy/pulsar/`) was retired with the
  Python build.** The host's event flow is NATS JetStream. No workflow
  in this repo has an `eventstream-it` job; the only eventstream job
  is `eventstream-ts` (in `packages/eventstream-ts/`, GitHub-hosted),
  and `packages/eventstream-ts/src/pulsar.ts` is a client library that
  references none of the deleted broker configs.

## Why this note exists

So that a reader (human or reviewer) does not mistake the historical
descriptions in `CHANGELOG.md`, `.receipts/` or the archive for the
current state of the tree: the pool, the controller, the desktop
runner image and the Pulsar broker configs are retired, deliberately,
and their operating manuals were removed with them.
