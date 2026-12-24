# W3 tranche 1 — removals: deadness record

Programme: cosmo-superlean-deepening, wave W3 (unsupported-code migration),
tranche 1. Base: main @ 1e8f4b3f. Every removal below was re-verified at
execution time; this record answers the review findings raised on the PR
(F-1..F-4) with the evidence, in-tree.

## 1. deploy/pulsar/integration/test_pulsar_integration.py — removed (answers F-3)

- The test imports `omega_prime.eventstream.adapters.pulsar` (and sibling
  `omega_prime.eventstream.*` modules). There are **zero** `omega_prime/`
  files on this branch — that Python build was shelved to
  `archive/python-build-final` (see ARCHIVE.md). The test therefore cannot
  even be collected, let alone run, on main: it is not live coverage of
  anything in this tree, it is an orphan of the archived build.
- `git grep test_pulsar_integration` excluding `.planning/`, `.receipts/`,
  `CHANGELOG.md`: no references. No workflow, script, or doc names it.
- The host's live flow leg is NATS JetStream (Elixir `gnat`), not Pulsar;
  `grep -i pulsar` over `.github/` and `omega_host/{lib,config,test}`: none.
- The rest of `deploy/pulsar/` (broker configs) is untouched by this tranche.

## 2. .planning/spikes/ Python (8 files) — removed

Historical spike code (spikes 001–003). Per-basename `git grep` outside
`.planning/`/`.receipts/`: no references (the `client.py` hits elsewhere are
the unrelated archived `omega_prime/substrate/client.py`). Spike READMEs and
result records remain in `.planning/spikes/` as the programme record.

## 3. packages/eventstream-ts/ — retired whole (answers F-2 and F-4)

- No production consumer exists in this repo: `git grep eventstream` over
  `omega_host/lib`, `omega_host/config`, `console/`, `omp-sandbox/src`,
  `session-provider/src`, and every `package.json` outside the package
  itself: **none**. Nothing imports `@omega-prime/eventstream`, and the
  package was never wired into any launch script or systemd unit.
- Owner design decision D2 (programme design record): a consumer-less,
  Pulsar-oriented SDK in a host whose live flow is JetStream is retired;
  it would only be ported if a consumer surfaced. None did, on re-verification.
- The schema bundles (F-4): the 12 `schemas/*.json` files are not referenced
  by the host (`git grep` for their names over `omega_host/`: none). The
  host's event vocabulary lives in its Elixir continuum modules. The bundles'
  only consumer was this package's own schema-contract test. Their Python
  originals remain in the archived build (branch
  `archive/python-build-final`, tag `python-build-final-2026-12-23`), so no
  authoritative copy is lost from the estate — it is recoverable in one
  checkout, exactly like the rest of the shelved build. The same applies to
  the package itself if a consumer ever appears.
- `src/native-schemas.generated.ts` could not be regenerated on this branch
  at all: its generator is an archived Python module. Retirement removes
  that unregenerable-generated-code trap with the package.

## 4. .github/workflows/ci.yml — removed with the package (answers F-1)

- ci.yml was **not** the repo's only CI workflow, and it contained exactly
  one job: `eventstream-ts`. The surviving workflows are untouched and keep
  gating every surviving tree: `host-ci.yml` (the host gate: mix test +
  cargo test), `console-ci.yml` + `console-sdk-anchor.yml` (console),
  `omp-sandbox.yml` (sandbox), `omega-ci-smoke.yml`, `muse-review.yml`.
- CONTRIBUTING.md was updated in this PR to describe exactly those
  surviving gates; README.md's layout table dropped the retired row.
- Keeping ci.yml would leave a workflow whose only job checks out a
  deleted directory and fails on every push — a permanently red gate, not
  a safety net.

## Gates at removal time

- omega_host `mix test`: exit 0, 325 passed (Elixir 1.20.5 / OTP 29).
- omega_host/native/omega_native `cargo test`: exit 0, 1 passed.
- No Bazel files exist in this repo (no WORKSPACE/BUILD/MODULE/*.bzl), so
  no Bazel target referenced any removed path.
