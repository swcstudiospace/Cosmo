<!-- openwiki:v1 {"module":".github","sourcesHash":"31aea5cb2b2c66cbdfc8a32fc3cfaae6366d63e8f4332e00aa8afd9755f0bc0e","sourceSha":"3ae1fa0ccd2d24d314d10f3df7900edb2ecda76e","sources":[".github/ISSUE_TEMPLATE/bug_report.yml",".github/ISSUE_TEMPLATE/config.yml",".github/ISSUE_TEMPLATE/feature_request.yml",".github/actionlint.yaml",".github/dependabot.yml",".github/workflows/bazel.yml",".github/workflows/ci-podman-single-id.sh",".github/workflows/console-ci.yml",".github/workflows/console-sdk-anchor.yml",".github/workflows/host-ci.yml",".github/workflows/kernel.yml",".github/workflows/muse-review.yml",".github/workflows/omp-sandbox.yml",".github/workflows/openwiki.yml",".github/workflows/session-provider-ci.yml"]} -->
# .github

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of the codebase defines the repository's GitHub issue templates, automation configuration, and continuous integration, review, and wiki workflows.

## Interface

- `.github/ISSUE_TEMPLATE/bug_report.yml` and `.github/ISSUE_TEMPLATE/feature_request.yml` define GitHub issue forms applied with the `bug` and `enhancement` labels respectively; `.github/ISSUE_TEMPLATE/config.yml` is the issue-template configuration that GitHub reads alongside them.
- `.github/workflows/bazel.yml`, `.github/workflows/console-ci.yml`, `.github/workflows/host-ci.yml`, `.github/workflows/kernel.yml`, `.github/workflows/omp-sandbox.yml`, and `.github/workflows/session-provider-ci.yml` are event-triggered workflows invoked by GitHub on `pull_request`, `push` to `main`, and in several cases `workflow_dispatch`, with path filters as written in each file.
- `.github/workflows/console-sdk-anchor.yml` is invoked on `pull_request_target` for changes under `console/vendor/**`, `console/bun.lock`, `console/scripts/verify-sdk-anchor.mjs`, and itself.
- `.github/workflows/muse-review.yml` is invoked on `pull_request` (`opened`, `synchronize`, `reopened`) and on `workflow_dispatch` with inputs `pr_number`, `head_ref`, `head_sha`, and `head_author`.
- `.github/workflows/openwiki.yml` is invoked on `push` to `main` and on `workflow_dispatch` with the `max_pages` input, and exposes the `build` job output `publishable` to its `publish` job.
- `.github/workflows/ci-podman-single-id.sh` is a shell entry point dispatched on its first argument: `setup`, `install-shims DEST`, and `install-engine DEST`; any other argument prints a usage line and exits 2. No workflow in the provided sources invokes it.
- `.github/actionlint.yaml` declares the `omega-ci` self-hosted runner label, and `.github/dependabot.yml` configures Dependabot version 2 updates.

## Contracts

- In `.github/ISSUE_TEMPLATE/bug_report.yml`, the fields `what`, `repro`, `expected`, and `version` are required, and the `secrets` checkbox option is required; in `.github/ISSUE_TEMPLATE/feature_request.yml`, `user` and `scope` are required and `verify` is optional.
- `.github/ISSUE_TEMPLATE/config.yml` sets `blank_issues_enabled: false`.
- Most workflows set top-level `permissions: contents: read`. Exceptions in the provided code: `.github/workflows/muse-review.yml` grants its `muse-review` job `contents: write`, `checks: write`, and `pull-requests: write` under a read-only top level, and `.github/workflows/openwiki.yml` grants only its `publish` job `contents: write` while `build` retains `contents: read`.
- Several jobs carry the guard `github.event_name != 'pull_request' || github.event.pull_request.head.repo.full_name == github.repository`, which skips the job for fork pull requests; `.github/workflows/openwiki.yml` instead gates `build` on `github.ref == 'refs/heads/main'`.
- `.github/workflows/bazel.yml` fails the job if any committed file's basename case-insensitively equals `user.bazelrc`, if a committed `.bazelrc` imports anything, or if `tools/bazel.rc` is committed, and fails if `MODULE.bazel.lock` is not tracked.
- `.github/workflows/console-sdk-anchor.yml` checks out the base branch into `base` and the pull request head into `pr` with sparse checkout of `console/vendor`, then runs only `base/console/scripts/verify-sdk-anchor.mjs` against files under `pr/` and `base/`.
- `.github/workflows/muse-review.yml` resolves the reviewer pin from the base branch's `.github/workflows/muse-review.yml` via the GitHub API; it exits 1 when the base SHA, the base file, or a whole-token 40-hex `REVIEWER_REF` cannot be obtained, and emits the `drift` output when the base pin differs from the local `REVIEWER_REF`.
- `.github/workflows/ci-podman-single-id.sh` runs under `set -eu`, requires `RUNNER_TEMP`, `GITHUB_ENV`, and `GITHUB_PATH` in `setup`, and exits 1 after printing diagnostics if `podman info` fails; its generated `newuidmap`/`newgidmap` shims write a single-ID mapping, and its generated `docker`/`podman` shims exec `/usr/bin/podman`.
- `.github/workflows/openwiki.yml` sets `publishable=true` only when the wiki CLI exits 0 or 1, and `publish` runs only when that output is `true`.

## Connections

- Workflows select runners through repository variables such as `vars.CI_RUNNER` and `vars.CI_REVIEW_RUNNER`, falling back to `ubuntu-latest` or `ubuntu-24.04`; `.github/workflows/kernel.yml` runs directly on `ubuntu-24.04`.
- External actions, toolchains, and tools referenced include `actions/checkout`, `bazel-contrib/setup-bazel`, `oven-sh/setup-bun`, `erlef/setup-beam`, `Swatinem/rust-cache`, Bazel/Bazelisk, Cargo, Elixir/OTP, Node, Bun, Python, and Podman/Buildah, at the versions and commit pins written in each file.
- `.github/workflows/muse-review.yml` and `.github/workflows/openwiki.yml` check out or clone `swcstudiospace/ultrathink`, download a Muse binary from a lookaside manifest URL, and read secrets including `MUSE_AUTH_JSON`, `MUSE_OAUTH_TOKEN`, `MUSE_BOT_APP_ID`, and `MUSE_BOT_PRIVATE_KEY`.
- `.github/dependabot.yml` watches only the `github-actions` ecosystem at directory `/` on a weekly schedule with `open-pull-requests-limit: 5`.

## Review notes

- When changing `.github/workflows/muse-review.yml`, check the `REVIEWER_REF` format, the model-fallback verification against the checked-out driver source, `persist-credentials: false` on checkouts, and that the final step still runs the reviewer from `$RUNNER_TEMP` rather than the pull request tree.
- In `.github/workflows/console-sdk-anchor.yml`, check that no step installs, builds, or executes anything from the `pr` checkout and that the base checkout still supplies the verification script and pins.
- In `.github/workflows/openwiki.yml`, check that `build` and `publish` keep their separate permission sets, that `publish` performs no checkout, and that the `publishable` output still gates artifact upload and publishing.
- In `.github/workflows/bazel.yml`, check the `user.bazelrc`/`tools/bazel.rc` refusal steps and the tracked-`MODULE.bazel.lock` check run before `bazel build` and `bazel test`.
- When bumping pins, check that the duplicated `MUSE_VERSION` and `MUSE_SHA256` values in `.github/workflows/muse-review.yml` and `.github/workflows/openwiki.yml` stay in step, and that the pinned OpenWiki generator SHA in `.github/workflows/openwiki.yml` is updated in both places it appears.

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
