<!-- openwiki:v1 {"module":".github","sourcesHash":"b2f757b788ba054918ad06db99e6c653a4691c79b16bf1b23a0bd05be556622d","sourceSha":"437250e83ae5737485b9ade2fd42c9ac6a042d09","sources":[".github/ISSUE_TEMPLATE/bug_report.yml",".github/ISSUE_TEMPLATE/config.yml",".github/ISSUE_TEMPLATE/feature_request.yml",".github/actionlint.yaml",".github/dependabot.yml",".github/workflows/bazel.yml",".github/workflows/ci-podman-single-id.sh",".github/workflows/console-ci.yml",".github/workflows/console-sdk-anchor.yml",".github/workflows/duet-connector-ci.yml",".github/workflows/host-ci.yml",".github/workflows/kernel.yml",".github/workflows/muse-review.yml",".github/workflows/openwiki.yml",".github/workflows/session-provider-ci.yml"]} -->
# .github

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of the codebase configures GitHub issue intake, dependency automation, linting, and continuous integration for the repository.

## Interface

- `.github/ISSUE_TEMPLATE/bug_report.yml` and `.github/ISSUE_TEMPLATE/feature_request.yml` define issue forms selected from GitHub's issue interface. `.github/ISSUE_TEMPLATE/config.yml` is read by GitHub to disable blank issues and provide contact links.
- `.github/dependabot.yml` is read by Dependabot. `.github/actionlint.yaml` is read by actionlint.
- `.github/workflows/bazel.yml` runs on pull requests, pushes to `main`, and manual dispatch.
- `.github/workflows/console-ci.yml` runs on pull requests and pushes to `main` affecting `console/**` or itself.
- `.github/workflows/console-sdk-anchor.yml` runs on `pull_request_target` affecting `console/vendor/**`, `console/bun.lock`, `console/scripts/verify-sdk-anchor.mjs`, or itself.
- `.github/workflows/duet-connector-ci.yml` runs on pull requests and pushes to `main` affecting `duet-connector/**` or itself.
- `.github/workflows/host-ci.yml` runs on pull requests without path filters and on pushes to `main`.
- `.github/workflows/kernel.yml` runs on pull requests and pushes to `main` affecting `kernel/**`, `cosmo_host/native/cosmo_kernel/**`, or itself.
- `.github/workflows/muse-review.yml` runs on pull requests opened, synchronized, or reopened, and on manual dispatch requiring `pr_number`.
- `.github/workflows/openwiki.yml` runs on pushes to `main` and manual dispatch with optional `max_pages`.
- `.github/workflows/session-provider-ci.yml` runs on pull requests and pushes to `main` affecting `session-provider/**` or itself.
- `.github/workflows/ci-podman-single-id.sh` exposes `setup`, `install-shims DEST`, and `install-engine DEST`; its case statement exits `2` for other arguments. No caller for this script appears in the given sources.

## Contracts

- Bug reports require `what`, `repro`, `expected`, `version`, and the secrets checkbox. Feature requests require `user` and `scope`; `verify` is optional.
- Most workflows declare top-level `contents: read`. Exceptions in the given code are `.github/workflows/muse-review.yml`, whose job grants `contents: write`, `checks: write`, and `pull-requests: write`, and `.github/workflows/openwiki.yml`, whose `publish` job grants `contents: write`.
- Several jobs skip fork pull requests with `github.event_name != 'pull_request' || github.event.pull_request.head.repo.full_name == github.repository`.
- `.github/workflows/bazel.yml` exits `1` if tracked files include any case variant of `user.bazelrc`, `tools/bazel.rc`, or an import of `user.bazelrc`, if root `.bazelrc` contains an import, or if `MODULE.bazel.lock` is not tracked. It then runs `bazel build //... --config=ci` and `bazel test //... --config=ci`.
- `.github/workflows/console-sdk-anchor.yml` checks out the base branch into `base`, sparsely checks out only `console/vendor` from the pull request into `pr`, and runs `node base/console/scripts/verify-sdk-anchor.mjs` against the PR tarball and base-branch pins.
- `.github/workflows/muse-review.yml` exits `1` when pull-request coordinates cannot be resolved, the base SHA cannot be resolved, the base workflow cannot be read, or no whole-token 40-hex `REVIEWER_REF` is found. It also exits `1` when model fallbacks cannot be extracted or differ from the checked-out driver defaults, and when the Muse manifest SHA-256 differs from `MUSE_SHA256`.
- `.github/workflows/ci-podman-single-id.sh` requires `RUNNER_TEMP`, `GITHUB_ENV`, and `GITHUB_PATH` in `setup`; it exits `1` if `podman info` fails. Its generated `newuidmap` and `newgidmap` shims write a single-ID mapping to `/proc/$pid/uid_map` or `/proc/$pid/gid_map`.
- `.github/workflows/openwiki.yml` runs its `build` job only when `github.ref == 'refs/heads/main'`. The `publish` job runs only when the build output `publishable` is `true`.

## Connections

- Workflows consume GitHub Actions including `actions/checkout`, `actions/upload-artifact`, `actions/download-artifact`, `actions/cache`, `bazel-contrib/setup-bazel`, `oven-sh/setup-bun`, `erlef/setup-beam`, `actions/setup-node`, and `actions/setup-python`, several pinned by full SHA and others by version tag.
- Runner selection uses `vars.CI_RUNNER` or `vars.CI_REVIEW_RUNNER` with `ubuntu-latest`, `ubuntu-24.04`, or literal `ubuntu-24.04` fallbacks. `.github/actionlint.yaml` declares the self-hosted label `omega-ci`.
- `.github/workflows/muse-review.yml` and `.github/workflows/openwiki.yml` check out or clone `swcstudiospace/ultrathink`, download a Muse binary from `lookaside.facebook.com`, and read secrets including `MUSE_AUTH_JSON`, `MUSE_OAUTH_TOKEN`, `MUSE_BOT_APP_ID`, and `MUSE_BOT_PRIVATE_KEY`.
- `.github/workflows/kernel.yml` depends on `kernel/toolchain/fetch-rattle.sh`, `kernel/toolchain/use-release-rattle.sh`, `kernel/toolchain/test.sh`, a downloaded Bazelisk binary, and `kernel/conformance/run.exs`.
- `.github/workflows/ci-podman-single-id.sh` depends on `/usr/bin/podman`, `gcc`, and optionally `/dev/fuse` with `/usr/bin/fuse-overlayfs`.

## Review notes

- Check any expansion of `permissions`, removal of the same-repository guard, or new step executing code checked out from a pull request, especially in `.github/workflows/console-sdk-anchor.yml` and `.github/workflows/muse-review.yml`.
- Check changes to path filters, branch filters, concurrency groups, and `cancel-in-progress` values against the intended trigger set.
- In `.github/workflows/muse-review.yml`, check `REVIEWER_REF`, `MUSE_VERSION`, and `MUSE_SHA256` changes together and verify the reviewer resolution still reads the pin from the base branch.
- In `.github/workflows/openwiki.yml`, keep repository-code execution in the read-only `build` job and the `contents: write` token in `publish`.
- In `.github/workflows/bazel.yml`, verify changes to the `user.bazelrc`, `tools/bazel.rc`, import, and lockfile checks preserve the exit-`1` paths before Bazel runs.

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
- `.github/workflows/duet-connector-ci.yml`
- `.github/workflows/host-ci.yml`
- `.github/workflows/kernel.yml`
- `.github/workflows/muse-review.yml`
- `.github/workflows/openwiki.yml`
- `.github/workflows/session-provider-ci.yml`
