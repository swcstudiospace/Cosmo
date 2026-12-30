<!-- openwiki:v1 {"module":".github","sourcesHash":"7611c93c5762200bec94823cd9c098ff6221c587517770563e858adf2966c70b","sourceSha":"17e3dbda96490677a8c43170e48cf315880eb7d1","sources":[".github/ISSUE_TEMPLATE/bug_report.yml",".github/ISSUE_TEMPLATE/config.yml",".github/ISSUE_TEMPLATE/feature_request.yml",".github/actionlint.yaml",".github/dependabot.yml",".github/workflows/bazel.yml",".github/workflows/ci-podman-single-id.sh",".github/workflows/duet-connector-ci.yml",".github/workflows/host-ci.yml",".github/workflows/kernel.yml",".github/workflows/muse-review.yml",".github/workflows/openwiki.yml",".github/workflows/session-provider-ci.yml"]} -->
# .github

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This directory configures GitHub issue intake, dependency updates, lint checks, and the CI, review, and wiki automation for the repository.

## Interface

- `.github/ISSUE_TEMPLATE/bug_report.yml` and `.github/ISSUE_TEMPLATE/feature_request.yml` define the forms GitHub presents when an issue is opened; `.github/ISSUE_TEMPLATE/config.yml` sets `blank_issues_enabled: false` and lists two contact links. `.github/dependabot.yml` enables Dependabot, and `.github/actionlint.yaml` declares the `omega-ci` self-hosted runner label for actionlint.
- `.github/workflows/bazel.yml` (workflow `Bazel`), `.github/workflows/kernel.yml` (`kernel`), `.github/workflows/host-ci.yml` (`host-ci`), `.github/workflows/duet-connector-ci.yml` (`duet-connector-ci`), and `.github/workflows/session-provider-ci.yml` (`session-provider-ci`) run on `pull_request`, `push` to `main`, or both; `kernel`, `duet-connector-ci`, and `session-provider-ci` also filter on changed paths. `Bazel` and `.github/workflows/muse-review.yml` (`Muse Review`) and `.github/workflows/openwiki.yml` (`OpenWiki`) also accept `workflow_dispatch`.
- `.github/workflows/ci-podman-single-id.sh` is a shell entry point dispatching on its first argument: `setup`, `install-shims DEST`, and `install-engine DEST`; any other argument prints usage to stderr and exits 2. `setup` requires `RUNNER_TEMP`, `GITHUB_ENV`, and `GITHUB_PATH`, writes shims and config under `$RUNNER_TEMP/podman-single-id`, and appends exports to `GITHUB_ENV` and a path entry to `GITHUB_PATH`.

## Contracts

- Most workflows declare top-level `permissions: contents: read` and restrict `pull_request` jobs to same-repository heads via `github.event.pull_request.head.repo.full_name == github.repository`. `Muse Review` widens only its single job to `contents: write`, `checks: write`, `pull-requests: write`; `OpenWiki` widens only its `publish` job to `contents: write`.
- `.github/workflows/bazel.yml` fails the job if `git ls-files` contains `user.bazelrc` at any depth or case, if a committed rc file imports `user.bazelrc`, if `.bazelrc` contains any `import`, if `tools/bazel.rc` is tracked, or if `MODULE.bazel.lock` is not tracked; it then runs `bazel build //... --config=ci` and `bazel test //... --config=ci`.
- `.github/workflows/muse-review.yml` resolves the reviewer pin from the base branch's copy of itself via the GitHub API, requires that token to match `^[0-9a-f]{40}$`, and exits 1 if the base SHA, the base file, or the pin cannot be obtained. It exits 1 when the caller model fallbacks extracted from the workflow differ from the pinned driver's defaults, and when an installed Muse credential file fails the `muse usage` preflight. It always adds the `muse:no-fix` label to the PR before running the driver.
- `.github/workflows/openwiki.yml` runs its `build` job only when `github.ref == 'refs/heads/main'`; the job emits `publishable=true` only when the generator exit status is 0 or 1, and `publish` runs only when that output is `true` and the run was not cancelled. `publish` replaces `index.md` and `pages/` wholesale and exits 0 without committing when the staged diff is empty.
- `.github/workflows/kernel.yml` downloads Bazelisk 1.31.0 over HTTPS, verifies a hard-coded SHA-256 before installing it, and runs Rattle and Rust ports against the same conformance files, accumulating failures into a single exit status.
- Both issue templates mark most fields `required: true`; the bug report also requires the secrets checkbox. `feature_request.yml` leaves its `verify` field optional.

## Connections

- Workflows consume pinned third-party actions (`actions/checkout`, `actions/setup-node`, `erlef/setup-beam`, `oven-sh/setup-bun`, `actions/setup-python`, `bazel-contrib/setup-bazel`, `actions/cache`, artifact actions) and repository variables `CI_RUNNER` and `CI_REVIEW_RUNNER` with hosted-runner fallbacks.
- `.github/workflows/muse-review.yml` and `.github/workflows/openwiki.yml` fetch the Muse binary from a lookaside manifest, check `swcstudiospace/ultrathink` out at a pinned ref, and read secrets including `MUSE_AUTH_JSON`, `MUSE_OAUTH_TOKEN`, `QWEN_AUTH_JSON`, and provider API keys. `.github/workflows/host-ci.yml` drives `mix` and `cargo` inside `cosmo_host`; `.github/workflows/ci-podman-single-id.sh` calls `/usr/bin/podman`, `gcc`, and optionally `/usr/bin/fuse-overlayfs`.

## Review notes

- Check any change to `permissions:`, the same-repository `if:` guards, or the `workflow_dispatch` inputs in `.github/workflows/muse-review.yml`, since those bound which code runs with write tokens and secrets.
- Check pinned action SHAs, `REVIEWER_REF`, and `MUSE_VERSION`/`MUSE_SHA256` together; the Muse pin appears in both `.github/workflows/muse-review.yml` and `.github/workflows/openwiki.yml`, and only one of them is enforced against the other by code.
- Check `paths:` filters against the directories each workflow actually exercises, and `runs-on` expressions against `.github/actionlint.yaml` labels.
- In `.github/workflows/ci-podman-single-id.sh`, check changes to the generated `newuidmap`/`newgidmap` shims, the fakechown preload, and the `GITHUB_PATH` prepend, since later steps resolve `podman` and `docker` through that directory.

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
