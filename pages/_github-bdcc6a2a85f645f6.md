<!-- openwiki:v1 {"module":".github","sourcesHash":"f0ba8fed1eb68fabfd45f94214fdcfc638ef79276740f7e60deddbe95f1327e2","sourceSha":"dc630993113e436eca9d3e56268f99d88e851585","sources":[".github/ISSUE_TEMPLATE/bug_report.yml",".github/ISSUE_TEMPLATE/config.yml",".github/ISSUE_TEMPLATE/feature_request.yml",".github/actionlint.yaml",".github/dependabot.yml",".github/workflows/bazel.yml",".github/workflows/ci-podman-single-id.sh",".github/workflows/host-ci.yml",".github/workflows/kernel.yml",".github/workflows/muse-review.yml",".github/workflows/omp-sandbox.yml",".github/workflows/openwiki.yml",".github/workflows/session-provider-ci.yml"]} -->
# .github

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This directory configures GitHub issue intake, automation settings, and the CI, review, and wiki workflows for the repository.

## Interface

- `.github/ISSUE_TEMPLATE/bug_report.yml` defines a `bug`-labelled form with required `what`, `repro`, `expected`, and `version` fields plus a required no-secrets checkbox; `.github/ISSUE_TEMPLATE/feature_request.yml` defines an `enhancement`-labelled form with required `user` and `scope` fields and an optional `verify` field; `.github/ISSUE_TEMPLATE/config.yml` sets `blank_issues_enabled: false` and links to `docs` and to the GitHub security-advisory form.
- `.github/workflows/bazel.yml` exposes job `bazel` on `pull_request`, pushes to `main`, and `workflow_dispatch`; `.github/workflows/host-ci.yml` exposes job `host` on pushes to `main` and pull requests, with `working-directory: cosmo_host`; `.github/workflows/kernel.yml` exposes job `kernel` only for `kernel/**`, `cosmo_host/native/cosmo_kernel/**`, and itself; `.github/workflows/omp-sandbox.yml` exposes job `rust` for `omp-sandbox/**` and itself plus `workflow_dispatch`; `.github/workflows/session-provider-ci.yml` exposes job `session-provider` for `session-provider/**` and itself.
- `.github/workflows/muse-review.yml` runs job `muse-review` on `pull_request` types `opened`, `synchronize`, `reopened` and on `workflow_dispatch` with `pr_number`, `head_ref`, `head_sha`, and `head_author`; `.github/workflows/openwiki.yml` runs `build` then `publish` on pushes to `main` and `workflow_dispatch` with `max_pages` default `30`.
- `.github/workflows/ci-podman-single-id.sh` dispatches on `$1`: `setup`, `install-shims DEST`, and `install-engine DEST`; any other value prints usage to stderr and exits 2.

## Contracts

- Most jobs gate pull requests with `github.event.pull_request.head.repo.full_name == github.repository`; `.github/workflows/bazel.yml`, `.github/workflows/kernel.yml`, `.github/workflows/muse-review.yml`, `.github/workflows/host-ci.yml`, `.github/workflows/omp-sandbox.yml`, and `.github/workflows/session-provider-ci.yml` use that expression or an event-name variant of it. Top-level `permissions` are `contents: read` except where a job widens them: `muse-review` to `contents: write`, `checks: write`, `pull-requests: write`, and `openwiki` `publish` to `contents: write`.
- `.github/workflows/bazel.yml` fails if `git ls-files` finds any `user.bazelrc` basename case-insensitively, if `git grep` finds a `user.bazelrc` import in `*.bazelrc`/`.bazelrc`, if `.bazelrc` contains any `import`/`try-import` line, or if `tools/bazel.rc` is tracked; it also fails when `MODULE.bazel.lock` is not tracked, then runs `bazel build //... --config=ci` and `bazel test //... --config=ci`.
- `.github/workflows/kernel.yml` downloads Bazelisk `1.31.0`, verifies it against a fixed SHA-256, then runs `toolchain/fetch-rattle.sh`, `toolchain/use-release-rattle.sh`, `toolchain/test.sh`, builds Rattle and Rust ports, and runs `conformance/run.exs` for both implementations, accumulating failures into one exit status.
- `.github/workflows/muse-review.yml` resolves PR coordinates, reads `REVIEWER_REF` from the base branch's copy of itself via the GitHub contents API, requires exactly 40 lowercase hex characters, and exits 1 on any resolution failure; it then extracts caller and driver model fallbacks and exits 1 if either extraction is empty or the values differ.
- `.github/workflows/ci-podman-single-id.sh` `setup` requires `RUNNER_TEMP`, `GITHUB_ENV`, and `GITHUB_PATH`, writes `newuidmap`/`newgidmap` shims that emit a single-ID map, writes `docker`/`podman` shims exec'ing `/usr/bin/podman`, compiles `ci-fakechown.so` whose `chown` family returns 0, writes storage and containers config under `RUNNER_TEMP/podman-single-id`, appends to `GITHUB_PATH` and `GITHUB_ENV`, and exits 1 with diagnostics if `podman info` fails.
- `.github/workflows/openwiki.yml` `build` outputs `publishable` only when the generator exits 0 or 1, and `publish` runs only when that output is `true`; `publish` replaces `index.md` and `pages/` from the downloaded artifact before committing.

## Connections

- Workflows read repository variables `vars.CI_RUNNER` and `vars.CI_REVIEW_RUNNER`, and secrets including `MUSE_OAUTH_TOKEN`, `MUSE_AUTH_JSON`, `MUSE_BOT_APP_ID`, `MUSE_BOT_PRIVATE_KEY`, `QWEN_AUTH_JSON`, `ANTHROPIC_API_KEY`, `DEEPSEEK_API_KEY`, `OPENROUTER_API_KEY`, `SUBSTRATE_URL`, `SUBSTRATE_TOKEN`, and `MUSE_PANEL_SECRET`.
- `.github/workflows/muse-review.yml` and `.github/workflows/openwiki.yml` clone `swcstudiospace/ultrathink` at pinned refs, download a Muse binary whose manifest SHA-256 must equal a pinned value, and use `actions/checkout`, `oven-sh/setup-bun`, `actions/setup-python`, and `actions/setup-node` at pinned SHAs.
- `.github/dependabot.yml` watches only `github-actions` at `/` weekly with `open-pull-requests-limit: 5`; `.github/actionlint.yaml` declares the self-hosted runner label `omega-ci`.

## Review notes

- Check that any `REVIEWER_REF` change in `.github/workflows/muse-review.yml` keeps the caller fallbacks for `ULTRATHINK_CLAUDE_REVIEW_MODEL` and `ULTRATHINK_DEEPSEEK_REVIEW_MODEL` equal to the driver defaults the verify step greps from `src/review/api-providers.ts`, and that `MUSE_VERSION`/`MUSE_SHA256` move together in both `muse-review.yml` and `openwiki.yml`.
- Check that trigger `paths:` filters, job `if:` guards, and `concurrency` settings (`cancel-in-progress: true` in `bazel.yml` and `kernel.yml`, `false` in `host-ci.yml`, `muse-review.yml`, `omp-sandbox.yml`, and `openwiki.yml`) still match the directories each job builds.
- In `.github/workflows/ci-podman-single-id.sh`, check that the `install-engine` case remains reachable despite the usage string naming only `setup | install-shims DEST`, and that `GITHUB_PATH` ordering still puts the shim directory before `/usr/bin`.

<!-- openwiki:generated -->

## Files

- `.github/ISSUE_TEMPLATE/bug_report.yml`
- `.github/ISSUE_TEMPLATE/config.yml`
- `.github/ISSUE_TEMPLATE/feature_request.yml`
- `.github/actionlint.yaml`
- `.github/dependabot.yml`
- `.github/workflows/bazel.yml`
- `.github/workflows/ci-podman-single-id.sh`
- `.github/workflows/host-ci.yml`
- `.github/workflows/kernel.yml`
- `.github/workflows/muse-review.yml`
- `.github/workflows/omp-sandbox.yml`
- `.github/workflows/openwiki.yml`
- `.github/workflows/session-provider-ci.yml`
