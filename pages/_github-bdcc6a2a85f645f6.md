<!-- openwiki:v1 {"module":".github","sourcesHash":"b115b19e27bc4d23581f0bf65274262b6e6d95d89209ac5d65e37e3ce6ff759c","sourceSha":"92359bccff2f0d82fe9a684c7deaa7083ea38bf0","sources":[".github/ISSUE_TEMPLATE/bug_report.yml",".github/ISSUE_TEMPLATE/config.yml",".github/ISSUE_TEMPLATE/feature_request.yml",".github/actionlint.yaml",".github/dependabot.yml",".github/workflows/bazel.yml",".github/workflows/ci-podman-single-id.sh",".github/workflows/console-ci.yml",".github/workflows/console-sdk-anchor.yml",".github/workflows/host-ci.yml",".github/workflows/kernel.yml",".github/workflows/muse-review.yml",".github/workflows/omp-sandbox.yml",".github/workflows/openwiki.yml",".github/workflows/session-provider-ci.yml"]} -->
# .github

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of the codebase defines the repository's GitHub issue intake, automation configuration, and continuous integration workflows.

## Interface

- `.github/ISSUE_TEMPLATE/bug_report.yml` and `.github/ISSUE_TEMPLATE/feature_request.yml` define the GitHub issue forms; `.github/ISSUE_TEMPLATE/config.yml` disables blank issues and adds Documentation and Security reports contact links.
- `.github/dependabot.yml` configures weekly `github-actions` updates with `open-pull-requests-limit: 5`.
- `.github/actionlint.yaml` declares `omega-ci` as a valid self-hosted runner label.
- `.github/workflows/bazel.yml`, `.github/workflows/console-ci.yml`, `.github/workflows/host-ci.yml`, `.github/workflows/kernel.yml`, `.github/workflows/omp-sandbox.yml`, and `.github/workflows/session-provider-ci.yml` run on `pull_request`, `push` to `main`, or both, several path-filtered; `.github/workflows/bazel.yml`, `.github/workflows/omp-sandbox.yml`, and `.github/workflows/kernel.yml` also support other triggers shown in the sources.
- `.github/workflows/console-sdk-anchor.yml` runs on `pull_request_target` for `console/vendor/**`, `console/bun.lock`, `console/scripts/verify-sdk-anchor.mjs`, and itself.
- `.github/workflows/muse-review.yml` runs on `pull_request` (`opened`, `synchronize`, `reopened`) and `workflow_dispatch` with `pr_number`, `head_ref`, `head_sha`, and `head_author` inputs.
- `.github/workflows/openwiki.yml` runs on `push` to `main` and `workflow_dispatch` with `max_pages`, exposing a `publishable` output from its `build` job to its `publish` job.
- `.github/workflows/ci-podman-single-id.sh` dispatches on `setup`, `install-shims DEST`, and `install-engine DEST`; other arguments print usage to stderr and exit 2.

## Contracts

- The bug form requires `what`, `repro`, `expected`, `version`, and the secrets checkbox; the feature form requires `user` and `scope`, with `verify` optional.
- Most jobs set top-level `permissions: contents: read` and skip fork pull requests with `github.event.pull_request.head.repo.full_name == github.repository`; `.github/workflows/muse-review.yml` and `.github/workflows/openwiki.yml` grant `contents: write`, `checks: write`, and `pull-requests: write` only at job level in the jobs shown.
- `.github/workflows/bazel.yml` fails if `git ls-files` contains any `user.bazelrc` (case-insensitive basename), `tools/bazel.rc`, or if committed rc files contain an `import`/`try-import` of `user.bazelrc`, and fails if `MODULE.bazel.lock` is not tracked.
- `.github/workflows/console-sdk-anchor.yml` checks out the base branch to `base` and the PR head to `pr` with sparse checkout of `console/vendor`, then runs `node base/console/scripts/verify-sdk-anchor.mjs` against the PR tarball and base-branch pin files.
- `.github/workflows/ci-podman-single-id.sh` requires `RUNNER_TEMP`, `GITHUB_ENV`, and `GITHUB_PATH` in `setup`, writes `newuidmap`/`newgidmap`/`docker`/`podman` shims and storage/container configs under `RUNNER_TEMP/podman-single-id`, compiles a `chown`/`lchown`/`fchown`/`fchownat` stub returning 0, and exits 1 with `diagnose` output if `podman info` fails.
- `.github/workflows/muse-review.yml` resolves the reviewer pin from the base branch file via the GitHub API, requires the whole token to match `^[0-9a-f]{40}$`, and exits 1 on missing base SHA, unreadable base file, or invalid pin; it also exits 1 if caller model fallbacks cannot be extracted or differ from the reviewer source defaults, or if Muse credential preflight fails when `MUSE_AUTH_JSON` is set.
- `.github/workflows/openwiki.yml` restricts `build` to `refs/heads/main`, sets `publishable=true` only for build exit codes 0 or 1, uploads the artifact only when not cancelled and publishable, and `publish` replaces `index.md` and `pages` before committing.

## Connections

- Workflows consume GitHub `vars.CI_RUNNER` and `vars.CI_REVIEW_RUNNER`, `secrets.MUSE_OAUTH_TOKEN`, `secrets.MUSE_AUTH_JSON`, `secrets.QWEN_AUTH_JSON`, bot and provider secrets in `.github/workflows/muse-review.yml`, and `github.token`.
- Pinned actions include `actions/checkout`, `bazel-contrib/setup-bazel`, `oven-sh/setup-bun`, `erlef/setup-beam`, `actions/cache`, `actions/upload-artifact`, and `actions/download-artifact`; external sources include `swcstudiospace/ultrathink` at pinned SHAs, the Muse lookaside manifest, Bazelisk, Rattle toolchain scripts under `kernel/toolchain/`, and `kernel/conformance/run.exs`.
- Jobs depend on Bun, Node, Python, Elixir/OTP 1.20.5/29, Cargo crates under `cosmo_host/native/`, Bazel targets `//...`, and, for the Podman helper, `podman`, `gcc`, `/dev/fuse`, and `fuse-overlayfs`.

## Review notes

- Check trigger paths, fork guards, `concurrency` groups and `cancel-in-progress`, timeouts, and any widening of `permissions` or removal of `persist-credentials: false`.
- Check that SHA pins for actions, `REVIEWER_REF`, the OpenWiki generator, Bazelisk, and Muse `MUSE_VERSION`/`MUSE_SHA256` are updated together where the same values appear in multiple files.
- Check that `.github/workflows/console-sdk-anchor.yml` gains no step executing code from `pr`, that `.github/workflows/openwiki.yml` keeps model execution out of `publish`, and that `.github/workflows/ci-podman-single-id.sh` changes keep `setup` and `install-shims` behaviour distinct.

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
