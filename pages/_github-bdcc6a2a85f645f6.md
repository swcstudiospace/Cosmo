<!-- openwiki:v1 {"module":".github","sourcesHash":"4195cda5c7b1c49015f13d128f2346681d540a6110dfb8a7cedbac6fafe541bb","sourceSha":"4123379f5186b1eb3bee9ae1f42a788db6c9c292","sources":[".github/ISSUE_TEMPLATE/bug_report.yml",".github/ISSUE_TEMPLATE/config.yml",".github/ISSUE_TEMPLATE/feature_request.yml",".github/actionlint.yaml",".github/dependabot.yml",".github/workflows/bazel.yml",".github/workflows/ci-podman-single-id.sh",".github/workflows/duet-connector-ci.yml",".github/workflows/host-ci.yml",".github/workflows/kernel.yml",".github/workflows/muse-review.yml",".github/workflows/openwiki.yml",".github/workflows/session-provider-ci.yml"]} -->
# .github

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This directory configures GitHub issue intake, automation settings, and CI, review, and wiki workflows for the repository.

## Interface

- `.github/ISSUE_TEMPLATE/bug_report.yml` and `.github/ISSUE_TEMPLATE/feature_request.yml` define issue forms; `.github/ISSUE_TEMPLATE/config.yml` sets `blank_issues_enabled: false` and two `contact_links`.
- `.github/dependabot.yml` defines one `github-actions` update entry with `directory: "/"`, weekly schedule, and `open-pull-requests-limit: 5`.
- `.github/actionlint.yaml` declares `omega-ci` under `self-hosted-runner.labels`.
- `.github/workflows/bazel.yml` exposes workflow `Bazel` on `pull_request`, `push` to `main`, and `workflow_dispatch`, with one `bazel` job.
- `.github/workflows/duet-connector-ci.yml`, `.github/workflows/host-ci.yml`, `.github/workflows/kernel.yml`, and `.github/workflows/session-provider-ci.yml` expose path- or branch-filtered `push` and `pull_request` jobs for `duet-connector/`, `cosmo_host/`, `kernel/`, and `session-provider/`.
- `.github/workflows/muse-review.yml` runs on `pull_request` types `opened`, `synchronize`, and `reopened`, and on `workflow_dispatch` with inputs `pr_number`, `head_ref`, `head_sha`, and `head_author`.
- `.github/workflows/openwiki.yml` runs on `push` to `main` and `workflow_dispatch` with input `max_pages`, with jobs `build` and `publish`.
- `.github/workflows/ci-podman-single-id.sh` dispatches on `$1`: `setup`, `install-shims DEST`, and `install-engine DEST`; other arguments print usage to stderr and exit 2.

## Contracts

- Most workflows set top-level `permissions: contents: read`. `.github/workflows/muse-review.yml` keeps top-level read permissions and grants its job `contents: write`, `checks: write`, and `pull-requests: write`. `.github/workflows/openwiki.yml` keeps `build` at `contents: read` and grants only `publish` `contents: write`.
- Several jobs use the guard `github.event_name != 'pull_request' || github.event.pull_request.head.repo.full_name == github.repository`, including `bazel`, `connector`, `host`, `kernel`, `session-provider`, and `muse-review`.
- `.github/workflows/bazel.yml` exits 1 if `git ls-files` finds `user.bazelrc` at any depth case-insensitively, if a committed rc file imports `user.bazelrc`, if `.bazelrc` contains any `import` or `try-import`, if `tools/bazel.rc` is tracked, or if `MODULE.bazel.lock` is not tracked. It then runs `bazel build //... --config=ci` and `bazel test //... --config=ci`.
- `.github/workflows/muse-review.yml` exits 1 when PR coordinates remain empty, when the base SHA cannot be resolved, when the base branch workflow cannot be read, or when the parsed `REVIEWER_REF` is not exactly 40 lowercase hex characters. It also exits 1 when caller model fallbacks cannot be extracted or differ from driver defaults, and when an installed Muse credential preflight fails.
- `.github/workflows/openwiki.yml` sets `publishable=true` only when the wiki CLI exit status is 0 or 1, uploads the artifact only when that output is true, and `publish` requires `needs.build.outputs.publishable == 'true'`.
- `.github/workflows/ci-podman-single-id.sh` uses `set -eu` in its main script and generated shims, requires `RUNNER_TEMP`, `GITHUB_ENV`, and `GITHUB_PATH` in `setup`, and exits 1 if `podman info` fails after setup.

## Connections

- Workflows consume repository variables `CI_RUNNER`, `CI_REVIEW_RUNNER`, and model override variables, and secrets including `MUSE_OAUTH_TOKEN`, `MUSE_AUTH_JSON`, `QWEN_AUTH_JSON`, `MUSE_BOT_APP_ID`, and `MUSE_BOT_PRIVATE_KEY`.
- Jobs depend on pinned external actions including `actions/checkout`, `actions/setup-node`, `actions/cache`, `actions/upload-artifact`, `actions/download-artifact`, `bazel-contrib/setup-bazel`, `erlef/setup-beam`, `oven-sh/setup-bun`, and `actions/setup-python`.
- `.github/workflows/muse-review.yml` and `.github/workflows/openwiki.yml` fetch code from `swcstudiospace/ultrathink`, download a Muse binary manifest from `lookaside.facebook.com`, and verify artifact hashes against pinned SHA256 values.
- `.github/workflows/kernel.yml` downloads Bazelisk `1.31.0`, verifies its SHA256, and runs scripts under `kernel/toolchain/`.

## Review notes

- Check any change to `permissions`, job-level `if` guards, `persist-credentials`, concurrency groups, and secret usage, especially in `.github/workflows/muse-review.yml` and `.github/workflows/openwiki.yml`.
- Check pinned action SHAs, `REVIEWER_REF`, Muse version and SHA256 pairs, Bazelisk version and SHA256, and runner fallbacks `${{ vars.CI_RUNNER || 'ubuntu-latest' }}` and `${{ vars.CI_REVIEW_RUNNER || 'ubuntu-latest' }}` or `ubuntu-24.04`.
- Check path filters and branch filters so a workflow still runs for its intended tree and does not run for unrelated changes.
- For `.github/workflows/ci-podman-single-id.sh`, verify generated shim argument handling, `GITHUB_PATH` and `GITHUB_ENV` writes, storage and containers config output, and exit codes for missing arguments.

<!-- openwiki:generated -->

## Files

- `.github/ISSUE_TEMPLATE/bug_report.yml`
- `.github/ISSUE_TEMPLATE/config.yml`
- `.github/ISSUE_TEMPLATE/feature_request.yml`
- `.github/actionlint.yaml`
- `.github/dependabot.yml`
- `.github/workflows/bazel.yml`
- `.github/workflows/ci-podman-single-id.sh`
- `.github/workflows/duet-connector-ci.yml`
- `.github/workflows/host-ci.yml`
- `.github/workflows/kernel.yml`
- `.github/workflows/muse-review.yml`
- `.github/workflows/openwiki.yml`
- `.github/workflows/session-provider-ci.yml`
