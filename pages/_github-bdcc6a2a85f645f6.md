<!-- openwiki:v1 {"module":".github","sourcesHash":"21d75cefb0af36cff0b4d745668d4dd0f408eff8c5d39d27e2493e20b66e4e32","sourceSha":"1b0e5c468fef95d0c5cc7edf0c0c96dc30ed26b3","sources":[".github/ISSUE_TEMPLATE/bug_report.yml",".github/ISSUE_TEMPLATE/config.yml",".github/ISSUE_TEMPLATE/feature_request.yml",".github/actionlint.yaml",".github/dependabot.yml",".github/workflows/bazel.yml",".github/workflows/ci-podman-single-id.sh",".github/workflows/duet-connector-ci.yml",".github/workflows/host-ci.yml",".github/workflows/kernel.yml",".github/workflows/muse-review.yml",".github/workflows/openwiki.yml",".github/workflows/session-provider-ci.yml"]} -->
# .github

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of the codebase configures GitHub issue intake, dependency updates, linting metadata, and all GitHub Actions CI, review, and wiki automation for the repository.

## Interface

- `.github/ISSUE_TEMPLATE/bug_report.yml` and `.github/ISSUE_TEMPLATE/feature_request.yml` define GitHub issue forms; `.github/ISSUE_TEMPLATE/config.yml` disables blank issues and links to documentation and security advisories.
- `.github/workflows/bazel.yml` runs on pull requests, pushes to `main`, and manual dispatch; `.github/workflows/kernel.yml`, `.github/workflows/duet-connector-ci.yml`, and `.github/workflows/session-provider-ci.yml` are path-filtered push/pull-request workflows; `.github/workflows/host-ci.yml` runs on pushes to `main` and all pull requests.
- `.github/workflows/muse-review.yml` runs on pull-request open/synchronize/reopen and manual dispatch with PR inputs; `.github/workflows/openwiki.yml` runs on pushes to `main` and manual dispatch.
- `.github/workflows/ci-podman-single-id.sh` dispatches on `setup`, `install-shims DEST`, and `install-engine DEST`, exiting `2` with a usage message otherwise.

## Contracts

- Most jobs set top-level `permissions: contents: read` and skip fork pull requests via `github.event.pull_request.head.repo.full_name == github.repository`; `.github/workflows/muse-review.yml` escalates to `contents: write`, `checks: write`, `pull-requests: write` only at job level.
- `.github/workflows/bazel.yml` fails if any committed file is case-insensitively named `user.bazelrc`, if any committed rc file imports `user.bazelrc`, if `.bazelrc` contains any import, if `tools/bazel.rc` is committed, or if `MODULE.bazel.lock` is not tracked; it then runs `bazel build //... --config=ci` and `bazel test //... --config=ci` and always uploads the lockfile artifact.
- `.github/workflows/kernel.yml` downloads Bazelisk 1.31.0 over HTTPS, verifies its SHA-256, and runs the same conformance files against both Rattle and Rust port binaries, accumulating failures before exiting.
- `.github/workflows/muse-review.yml` reads the `REVIEWER_REF` pin from the base branch's copy of itself via the GitHub API, requires exactly 40 hex characters, and exits `1` on any resolution failure with no fallback; it verifies the Muse manifest SHA-256 against its pin before download, checks caller model fallbacks against the pinned driver's defaults, and adds the `muse:no-fix` label before invoking the driver.
- `.github/workflows/openwiki.yml` separates a read-only `build` job (guarded to `refs/heads/main`) from a `contents: write` `publish` job that checks out no repository code; publishing proceeds only when the build output `publishable` is `true`, which is set only for generator exit codes 0 or 1.
- `.github/workflows/ci-podman-single-id.sh` requires `RUNNER_TEMP`, `GITHUB_ENV`, and `GITHUB_PATH` for `setup`, writes single-ID `newuidmap`/`newgidmap` shims, selects `overlay` with `fuse-overlayfs` only when `/dev/fuse` and the binary exist otherwise `vfs`, and exits `1` if `podman info` fails.

## Connections

- Workflows consume repository variables `CI_RUNNER` and `CI_REVIEW_RUNNER`, falling back to `ubuntu-latest` or `ubuntu-24.04`, and external actions pinned by full SHA throughout.
- `.github/workflows/muse-review.yml` and `.github/workflows/openwiki.yml` fetch code from `swcstudiospace/ultrathink` at pinned refs, download a pinned Muse binary, and read secrets including `MUSE_AUTH_JSON`, `MUSE_OAUTH_TOKEN`, `MUSE_BOT_APP_ID`, `MUSE_BOT_PRIVATE_KEY`, `QWEN_AUTH_JSON`, and provider API keys scoped to single steps.
- `.github/workflows/host-ci.yml` depends on Elixir 1.20.5/OTP 29 via `erlef/setup-beam`, Cargo from the runner image, and `bubblewrap`; `.github/dependabot.yml` watches only the `github-actions` ecosystem weekly with a limit of 5 open pull requests; `.github/actionlint.yaml` registers the `omega-ci` self-hosted runner label.

## Review notes

- Check that any new workflow keeps read-only top-level permissions, retains the same-repository fork guard, pins actions and binaries by SHA or digest, and does not persist credentials into PR-controlled checkouts.
- In `.github/workflows/bazel.yml`, recheck the `user.bazelrc`, import, `tools/bazel.rc`, and lockfile guards together, since they are the only pre-build checks.
- In `.github/workflows/muse-review.yml`, verify `REVIEWER_REF` bumps update the model-fallback strings and that the base-branch resolution step still fails closed; note the workflow file itself still executes from the PR merge ref.
- In `.github/workflows/openwiki.yml`, keep generator execution in the read-only job and the write token in the publish job, and bump the generator SHA in both the header and the clone step.
- In `.github/workflows/ci-podman-single-id.sh`, test `install-shims` output directly and confirm `setup` still validates with `podman info` before reporting a driver.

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
