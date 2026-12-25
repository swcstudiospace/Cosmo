<!-- openwiki:v1 {"module":".github","sourcesHash":"37f64451689ccd77df6e9e7559ff4b9aeac9bb5843b9c68d6afbb5add51cc1e8","sourceSha":"7f7c3f795917e844dbc76f3e1d84ba8786350cab","sources":[".github/ISSUE_TEMPLATE/bug_report.yml",".github/ISSUE_TEMPLATE/config.yml",".github/ISSUE_TEMPLATE/feature_request.yml",".github/actionlint.yaml",".github/dependabot.yml",".github/workflows/bazel.yml",".github/workflows/ci-podman-single-id.sh",".github/workflows/console-ci.yml",".github/workflows/console-sdk-anchor.yml",".github/workflows/host-ci.yml",".github/workflows/kernel.yml",".github/workflows/muse-review.yml",".github/workflows/omp-sandbox.yml",".github/workflows/openwiki.yml",".github/workflows/session-provider-ci.yml"]} -->
# .github

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This module holds the repository's GitHub issue templates, automation configuration, and CI, review, and wiki workflows.

## Interface

- `.github/ISSUE_TEMPLATE/bug_report.yml` and `.github/ISSUE_TEMPLATE/feature_request.yml` define labelled issue forms; `.github/ISSUE_TEMPLATE/config.yml` disables blank issues and provides documentation and security-report links.
- `.github/dependabot.yml` configures weekly `github-actions` updates from `/`, limited to 5 open pull requests; `.github/actionlint.yaml` declares the `omega-ci` self-hosted runner label.
- `.github/workflows/bazel.yml` runs `bazel build //... --config=ci` and `bazel test //... --config=ci` on pull requests, pushes to `main`, and manual dispatch.
- `.github/workflows/console-ci.yml` runs Bun vendor verification, frozen install, typecheck, server build, and `bun test server/src` for `console/**` changes.
- `.github/workflows/console-sdk-anchor.yml` runs on `pull_request_target` for SDK-related paths and invokes `base/console/scripts/verify-sdk-anchor.mjs` against files checked out under `pr/` and `base/`.
- `.github/workflows/host-ci.yml`, `.github/workflows/kernel.yml`, `.github/workflows/omp-sandbox.yml`, and `.github/workflows/session-provider-ci.yml` run the host, kernel, sandbox, and session-provider test suites on their configured path filters or branch triggers.
- `.github/workflows/muse-review.yml` runs on pull requests and manual dispatch with a pull-request number, resolving the PR and reviewer before invoking `$RUNNER_TEMP/muse-reviewer/src/ship/muse-ci.ts`.
- `.github/workflows/openwiki.yml` runs on pushes to `main` and manual dispatch, with a `build` job producing wiki files and a dependent `publish` job pushing them.
- `.github/workflows/ci-podman-single-id.sh` dispatches `setup`, `install-shims DEST`, and `install-engine DEST`; other arguments print usage to stderr and exit 2.

## Contracts

- Bug reports require `what`, `repro`, `expected`, `version`, and the secrets checkbox; feature requests require `user` and `scope`, while `verify` is optional.
- Several workflows skip pull requests whose head repository differs from the base repository through a job- or workflow-level `if:` comparison.
- `.github/workflows/bazel.yml` fails if any tracked file is named `user.bazelrc` case-insensitively, if a committed rc file imports `user.bazelrc`, if `.bazelrc` contains an import, if `tools/bazel.rc` is tracked, or if `MODULE.bazel.lock` is not tracked; it always attempts to upload the lockfile as a 7-day artifact.
- `.github/workflows/console-sdk-anchor.yml` uses `contents: read`, checks out the base into `base`, checks out the PR head SHA with sparse checkout of `console/vendor` into `pr`, and runs the verification script from `base`.
- `.github/workflows/muse-review.yml` keeps top-level permissions read-only, grants its job `contents: write`, `checks: write`, and `pull-requests: write`, resolves the reviewer pin from the base branch's workflow file, requires that pin to match `^[0-9a-f]{40}$`, and exits 1 when resolution or extraction fails; it checks out the PR head with `persist-credentials: false`.
- `.github/workflows/openwiki.yml` restricts both jobs by branch or output state: `build` requires `github.ref == 'refs/heads/main'`, uploads only when `publishable` is `true`, and `publish` requires `needs.build.outputs.publishable == 'true'`.
- `.github/workflows/ci-podman-single-id.sh` runs under `set -eu`; `setup` requires `RUNNER_TEMP`, `GITHUB_ENV`, and `GITHUB_PATH`, writes shims and configuration under `$RUNNER_TEMP/podman-single-id`, appends the shim directory to `GITHUB_PATH`, writes environment values to `GITHUB_ENV`, and exits 1 if `podman info` fails.

## Connections

- Workflows reference repository paths including `console/**`, `cosmo_host`, `kernel/**`, `cosmo_host/native/cosmo_kernel/**`, `omp-sandbox/**`, and `session-provider/**`, plus their own files under `.github/workflows/`.
- Runner selection uses `vars.CI_RUNNER`, `vars.CI_REVIEW_RUNNER`, or explicit values such as `ubuntu-latest`, `ubuntu-24.04`; caching and cache saving in `.github/workflows/bazel.yml` depend on event type and ref.
- `.github/workflows/muse-review.yml` and `.github/workflows/openwiki.yml` fetch external sources, check out `swcstudiospace/ultrathink`, download a Muse binary using pinned version and SHA-256 values, and read secrets including `MUSE_AUTH_JSON` and provider API keys.
- `.github/workflows/ci-podman-single-id.sh` writes `newuidmap`, `newgidmap`, `docker`, and `podman` shims, compiles `ci-fakechown.so` with `gcc`, and exports Podman, Buildah, and runtime-directory settings through `GITHUB_ENV` and the current shell.

## Review notes

- Check trigger `paths`, branch filters, concurrency groups, and timeout changes against the suites each workflow is intended to gate.
- Check any change to `permissions`, checkout `ref` or `path`, `persist-credentials`, secret names, or steps that execute files from a pull-request checkout, especially in `.github/workflows/console-sdk-anchor.yml`, `.github/workflows/muse-review.yml`, and `.github/workflows/openwiki.yml`.
- Verify pinned action SHAs, tool versions, SHA-256 values, and `REVIEWER_REF` remain 40-hex where required and are updated consistently across `.github/workflows/muse-review.yml` and `.github/workflows/openwiki.yml`.
- When path filters, directory layouts, or test commands change, confirm the corresponding workflow still invokes the same build and test entry points shown above.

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
