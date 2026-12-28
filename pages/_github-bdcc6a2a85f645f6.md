<!-- openwiki:v1 {"module":".github","sourcesHash":"655dc7c48bed54caabe04e8fcfbc3637b2f98b90fd357cea92bdac4e05c28d2f","sourceSha":"f44f2ad4e54788a0bcc93cbb6fa61ec94788bee3","sources":[".github/ISSUE_TEMPLATE/bug_report.yml",".github/ISSUE_TEMPLATE/config.yml",".github/ISSUE_TEMPLATE/feature_request.yml",".github/actionlint.yaml",".github/dependabot.yml",".github/workflows/bazel.yml",".github/workflows/ci-podman-single-id.sh",".github/workflows/host-ci.yml",".github/workflows/kernel.yml",".github/workflows/muse-review.yml",".github/workflows/omp-sandbox.yml",".github/workflows/openwiki.yml",".github/workflows/session-provider-ci.yml"]} -->
# .github

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This directory configures GitHub issue intake, automated dependency updates, and CI workflows for the repository.

## Interface

- `.github/ISSUE_TEMPLATE/bug_report.yml` defines a `bug` form requiring what happened, reproduction, expected behaviour, version/commit, and a no-secrets checkbox; `.github/ISSUE_TEMPLATE/feature_request.yml` defines an `enhancement` form requiring user need and scope, with verification optional; `.github/ISSUE_TEMPLATE/config.yml` sets `blank_issues_enabled: false` and adds documentation and security-advisory contact links.
- `.github/dependabot.yml` configures one weekly `github-actions` update stream for `/` with `open-pull-requests-limit: 5`. `.github/actionlint.yaml` declares `omega-ci` as a self-hosted runner label.
- Workflows are entry points: `.github/workflows/bazel.yml` on pull request, push to `main`, and dispatch; `.github/workflows/host-ci.yml` on push to `main` and pull request; `.github/workflows/kernel.yml` and `.github/workflows/session-provider-ci.yml` on path-filtered pull requests and pushes; `.github/workflows/omp-sandbox.yml` on path-filtered push, pull request, and dispatch; `.github/workflows/muse-review.yml` on pull-request `opened`/`synchronize`/`reopened` and dispatch with `pr_number`, `head_ref`, `head_sha`, `head_author` inputs; `.github/workflows/openwiki.yml` on push to `main` and dispatch with `max_pages`.
- `.github/workflows/ci-podman-single-id.sh` dispatches on its first argument: `setup`, `install-shims DEST`, and `install-engine DEST` are implemented cases; its usage string names only the first two.

## Contracts

- Most workflows set top-level `permissions: contents: read`. `.github/workflows/muse-review.yml` adds top-level `checks: read` and `pull-requests: read`, then grants its job `contents: write`, `checks: write`, and `pull-requests: write`. `.github/workflows/openwiki.yml` keeps its `build` job read-only and gives only `publish` `contents: write`; `publish` runs only when `build` outputs `publishable == 'true'`.
- `.github/workflows/bazel.yml`, `.github/workflows/host-ci.yml`, `.github/workflows/kernel.yml`, `.github/workflows/muse-review.yml`, `.github/workflows/omp-sandbox.yml`, and `.github/workflows/session-provider-ci.yml` skip fork pull requests via a `head.repo.full_name == github.repository` job condition.
- `.github/workflows/bazel.yml` exits 1 if a committed `user.bazelrc` at any depth or case, any import of it, any import in the committed `.bazelrc`, or a committed `tools/bazel.rc` is found, and exits 1 if `MODULE.bazel.lock` is not tracked.
- `.github/workflows/muse-review.yml` resolves the reviewer pin from the base branch file at the base SHA, requires the whole token to match `^[0-9a-f]{40}$`, exits 1 on resolution or pin failure, emits drift when base and local pins differ, and checks out the PR head with `persist-credentials: false`. It also exits 1 when caller model fallbacks cannot be extracted from or do not match the pinned driver source, and its Muse installer exits 1 when the manifest lacks a linux x86 artifact or its sha256 differs from `MUSE_SHA256`.
- `.github/workflows/kernel.yml` verifies a pinned Bazelisk sha256 before installing it. `.github/workflows/ci-podman-single-id.sh` runs `set -eu`, requires `RUNNER_TEMP`, `GITHUB_ENV`, and `GITHUB_PATH` for `setup`, exits 1 if `podman info` fails, and exits 2 for unknown subcommands.
- `.github/workflows/openwiki.yml` requires `refs/heads/main` for `build`, exits 1 without `MUSE_AUTH_JSON` or on Muse preflight failure, marks output publishable only for generator status 0 or 1, and removes the credentials file in an `always()` step.

## Connections

- Workflows depend on repository variables `vars.CI_RUNNER` or `vars.CI_REVIEW_RUNNER` with `ubuntu-latest`/`ubuntu-24.04` fallbacks, except `.github/workflows/kernel.yml`, which runs directly on `ubuntu-24.04`.
- Third-party actions are referenced by full commit SHA in the workflows shown. `.github/workflows/muse-review.yml` and `.github/workflows/openwiki.yml` download a Muse binary from `lookaside.facebook.com`, check out `swcstudiospace/ultrathink` at a resolved or pinned ref, and consume secrets including `MUSE_AUTH_JSON`, `MUSE_OAUTH_TOKEN`, bot-app credentials, and provider API keys in the review step. `.github/workflows/openwiki.yml` clones the same repository for its generator. `.github/workflows/ci-podman-single-id.sh` writes `newuidmap`/`newgidmap`, `docker`/`podman`, storage, and containers configuration under `$RUNNER_TEMP/podman-single-id` and appends to `GITHUB_PATH` and `GITHUB_ENV`.

## Review notes

- Check any change to job-level `if:` guards, `permissions:`, `persist-credentials`, concurrency groups, and secret-bearing step `env:` blocks, especially in `.github/workflows/muse-review.yml` and `.github/workflows/openwiki.yml`.
- When bumping pins, check that action SHAs, `REVIEWER_REF`, Muse `MUSE_VERSION`/`MUSE_SHA256`, Bazelisk version/sha256, and the OpenWiki generator SHA change together where the code compares or pairs them.
- Check path filters against the directories each workflow builds, and runner expressions against `.github/actionlint.yaml` labels.
- For `.github/workflows/ci-podman-single-id.sh`, check shim argument handling, the implemented-but-unlisted `install-engine` case, generated file modes, and the `GITHUB_ENV`/`GITHUB_PATH` writes.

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
