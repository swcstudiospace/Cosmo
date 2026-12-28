<!-- openwiki:v1 {"module":".github","sourcesHash":"cc5ee4f5a8a9c20faf12a13b264262a0d9e9924f3f49389fa4319580ac08542c","sourceSha":"2e6478a9129aba4cf024adb2a00bb64845e59780","sources":[".github/ISSUE_TEMPLATE/bug_report.yml",".github/ISSUE_TEMPLATE/config.yml",".github/ISSUE_TEMPLATE/feature_request.yml",".github/actionlint.yaml",".github/dependabot.yml",".github/workflows/bazel.yml",".github/workflows/ci-podman-single-id.sh",".github/workflows/console-ci.yml",".github/workflows/console-sdk-anchor.yml",".github/workflows/host-ci.yml",".github/workflows/kernel.yml",".github/workflows/muse-review.yml",".github/workflows/omp-sandbox.yml",".github/workflows/openwiki.yml",".github/workflows/session-provider-ci.yml"]} -->
# .github

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This directory configures GitHub issue intake, dependency automation, and CI, review, and wiki workflows for the repository.

## Interface

- `.github/ISSUE_TEMPLATE/bug_report.yml` defines a `bug` form with required `what`, `repro`, `expected`, and `version` fields and a required no-secrets checkbox; `.github/ISSUE_TEMPLATE/feature_request.yml` defines an `enhancement` form with required `user` and `scope` fields and optional `verify`.
- `.github/ISSUE_TEMPLATE/config.yml` sets `blank_issues_enabled: false` and two `contact_links` for documentation and security advisories.
- `.github/dependabot.yml` schedules weekly `github-actions` updates from `/` with `open-pull-requests-limit: 5`; `.github/actionlint.yaml` declares the `omega-ci` self-hosted runner label.
- `.github/workflows/bazel.yml`, `.github/workflows/host-ci.yml`, and `.github/workflows/muse-review.yml` run on pull requests and, except `muse-review.yml`, pushes to `main`; `muse-review.yml` also takes `workflow_dispatch` inputs `pr_number`, `head_ref`, `head_sha`, and `head_author`.
- `.github/workflows/console-ci.yml`, `.github/workflows/kernel.yml`, `.github/workflows/omp-sandbox.yml`, and `.github/workflows/session-provider-ci.yml` are path-filtered to their respective trees; `.github/workflows/console-sdk-anchor.yml` runs on `pull_request_target` for `console/vendor/**`, `console/bun.lock`, `console/scripts/verify-sdk-anchor.mjs`, and itself.
- `.github/workflows/openwiki.yml` runs on pushes to `main` and `workflow_dispatch` with optional `max_pages` defaulting to `30`.
- `.github/workflows/ci-podman-single-id.sh` dispatches on `setup`, `install-shims DEST`, and `install-engine DEST`; other arguments print usage to stderr and exit `2`.

## Contracts

- Most jobs set top-level `permissions: contents: read`; `muse-review.yml` and `openwiki.yml` grant write permissions only at job level to the review and publish jobs respectively.
- Several jobs skip fork pull requests with `github.event.pull_request.head.repo.full_name == github.repository`.
- `.github/workflows/bazel.yml` fails if any tracked file is named `user.bazelrc` in any letter case, if a committed rc file imports `user.bazelrc`, if `.bazelrc` contains any `import`, if `tools/bazel.rc` is tracked, or if `MODULE.bazel.lock` is not tracked.
- `.github/workflows/console-sdk-anchor.yml` checks out the base branch into `base` and the PR head into `pr` with sparse checkout of `console/vendor`, then runs `node base/console/scripts/verify-sdk-anchor.mjs` against the PR tarball and base-branch pin files.
- `.github/workflows/muse-review.yml` resolves `REVIEWER_REF` from the base branch file via the GitHub API, requires exactly 40 lowercase hex characters, exits `1` on resolution or format failure with no fallback to the local pin, and emits a `drift` output when the pins differ. It also exits `1` when caller model fallbacks cannot be extracted from, or differ from, the pinned driver file, and when pinned Muse manifest hashes do not match.
- `.github/workflows/openwiki.yml` gates publishing on `steps.build.outputs.publishable`, set only when the generator exit status is `0` or `1`; its build job requires `github.ref == 'refs/heads/main'`.
- `.github/workflows/ci-podman-single-id.sh` requires `RUNNER_TEMP`, `GITHUB_ENV`, and `GITHUB_PATH` in `setup`, and exits `1` after printing diagnostics if `podman info` fails.

## Connections

- Jobs select runners via `vars.CI_RUNNER` or `vars.CI_REVIEW_RUNNER` with `ubuntu-latest` or `ubuntu-24.04` fallbacks; `.github/workflows/kernel.yml` hardcodes `ubuntu-24.04`.
- Workflows consume pinned external actions and tools including `actions/checkout`, `bazel-contrib/setup-bazel`, `oven-sh/setup-bun`, `erlef/setup-beam`, Bazelisk `1.31.0`, Bun `1.4.0`/`1.4.4`, Elixir `1.20.5`/OTP `29`, and Node `22.x`/`24`.
- `.github/workflows/muse-review.yml` and `.github/workflows/openwiki.yml` clone or check out `swcstudiospace/ultrathink` at pinned commits and download a Muse binary whose SHA-256 is compared to `MUSE_SHA256` before installation.
- Secrets referenced include `MUSE_OAUTH_TOKEN`, `MUSE_AUTH_JSON`, `MUSE_BOT_APP_ID`, `MUSE_BOT_PRIVATE_KEY`, `QWEN_AUTH_JSON`, `ANTHROPIC_API_KEY`, `DEEPSEEK_API_KEY`, `OPENROUTER_API_KEY`, `SUBSTRATE_URL`, `SUBSTRATE_TOKEN`, and `MUSE_PANEL_SECRET`.
- `.github/workflows/ci-podman-single-id.sh` writes `newuidmap`/`newgidmap` shims, `docker`/`podman` shims execing `/usr/bin/podman`, storage and containers configs under `$RUNNER_TEMP/podman-single-id`, and a `gcc`-compiled `ci-fakechown.so`.

## Review notes

- Check any change to `permissions`, the same-repository `if` guards, `persist-credentials`, or steps executing code from a PR checkout, especially in `console-sdk-anchor.yml` and `muse-review.yml`.
- Verify SHA-pinned actions, `REVIEWER_REF`, and `MUSE_VERSION`/`MUSE_SHA256` are updated consistently where the source repeats them, including the fallback-model check in `muse-review.yml`.
- Check trigger `paths` and `working-directory` values still match the trees each workflow builds, and that concurrency groups and `cancel-in-progress` settings are not weakened for `muse-review.yml` and `openwiki.yml`.
- For `ci-podman-single-id.sh`, check environment-variable exports to `GITHUB_ENV`/`GITHUB_PATH`, shim argument handling, and the `podman info` failure path.

<!-- openwiki:generated -->

## Files

- `.github/ISSUE_TEMPLATE/bug_report.yml`
- `.github/ISSUE_TEMPLATE/config.yml`
- `.github/ISSUE_TEMPLATE/feature_request.yml`
- `.github/actionlint.yaml`
- `.github/dependabot.yml`
- `.github/workflows/bazel.yml`
- `.github/workflows/ci-podman-single-id.sh`
- `.github/workflows/console-ci.yml`
- `.github/workflows/console-sdk-anchor.yml`
- `.github/workflows/host-ci.yml`
- `.github/workflows/kernel.yml`
- `.github/workflows/muse-review.yml`
- `.github/workflows/omp-sandbox.yml`
- `.github/workflows/openwiki.yml`
- `.github/workflows/session-provider-ci.yml`
