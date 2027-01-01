<!-- openwiki:v1 {"module":".github","sourcesHash":"3c9d6a210f20a21e29c737da3657c7a1d73d380ce22da68568091331e4823480","sourceSha":"a9d8f5001a7c820afa6aa9da518b5f90262c180a","sources":[".github/ISSUE_TEMPLATE/bug_report.yml",".github/ISSUE_TEMPLATE/config.yml",".github/ISSUE_TEMPLATE/feature_request.yml",".github/actionlint.yaml",".github/dependabot.yml",".github/workflows/bazel.yml",".github/workflows/ci-podman-single-id.sh",".github/workflows/console-ci.yml",".github/workflows/console-sdk-anchor.yml",".github/workflows/duet-connector-ci.yml",".github/workflows/host-ci.yml",".github/workflows/kernel.yml",".github/workflows/muse-review.yml",".github/workflows/openwiki.yml",".github/workflows/session-provider-ci.yml"]} -->
# .github

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of the codebase configures GitHub issue intake, dependency updates, linting, and continuous-integration workflows for the repository.

## Interface

- `.github/ISSUE_TEMPLATE/bug_report.yml`, `.github/ISSUE_TEMPLATE/feature_request.yml`, and `.github/ISSUE_TEMPLATE/config.yml` define issue forms and issue-page links; GitHub invokes them when a user opens an issue.
- `.github/dependabot.yml` configures Dependabot for the `github-actions` ecosystem at directory `/`, on a weekly schedule.
- `.github/actionlint.yaml` declares the custom self-hosted runner label `omega-ci` for actionlint.
- `.github/workflows/bazel.yml` runs on pull requests, pushes to `main`, and manual dispatch; `.github/workflows/kernel.yml`, `.github/workflows/console-ci.yml`, `.github/workflows/console-sdk-anchor.yml`, `.github/workflows/duet-connector-ci.yml`, and `.github/workflows/session-provider-ci.yml` are path-filtered pull-request/push workflows for their named trees.
- `.github/workflows/host-ci.yml` runs on pushes to `main` and all pull requests; `.github/workflows/muse-review.yml` runs on pull-request open/synchronize/reopen and manual dispatch with PR inputs; `.github/workflows/openwiki.yml` runs on pushes to `main` and manual dispatch.
- `.github/workflows/ci-podman-single-id.sh` exposes shell entry points `setup`, `install-shims DEST`, and `install-engine DEST`, dispatching on its first argument.

## Contracts

- Issue forms require their main text fields; `bug_report.yml` also requires the version input and the no-secrets checkbox. `config.yml` sets `blank_issues_enabled: false`.
- Most workflows set top-level `permissions: contents: read`; several jobs repeat the same-repository guard `github.event.pull_request.head.repo.full_name == github.repository` for pull requests.
- `.github/workflows/bazel.yml` exits 1 if a committed `user.bazelrc` at any depth/case, any `tools/bazel.rc`, an import of `user.bazelrc`, any import in `.bazelrc`, or a missing committed `MODULE.bazel.lock` is detected; it then runs `bazel build //... --config=ci` and `bazel test //... --config=ci`.
- `.github/workflows/console-sdk-anchor.yml` runs under `pull_request_target`, checks out the base branch to `base` and the PR head sparsely to `pr`, and runs `node base/console/scripts/verify-sdk-anchor.mjs` against files under `pr/console/vendor` and pins under `base/console/vendor`.
- `.github/workflows/muse-review.yml` resolves the reviewer pin from the base branch via the GitHub API, requires it to match `^[0-9a-f]{40}$`, exits 1 on resolution or format failure, checks out `swcstudiospace/ultrathink` at that resolved ref outside the PR tree, verifies caller model fallbacks against driver defaults, and runs the driver with an empty Bun config, `/dev/null` env file, and `--no-install`.
- `.github/workflows/openwiki.yml` splits work into a read-only `build` job gated to `refs/heads/main` and a `publish` job with `contents: write` that downloads the artifact and pushes to the `openwiki` branch; build exit statuses above 1 do not set `publishable`.
- `.github/workflows/ci-podman-single-id.sh` requires `RUNNER_TEMP`, `GITHUB_ENV`, and `GITHUB_PATH` in `setup`, writes ID-map and engine shims, storage/containers config, and environment entries, and exits 1 if `podman info` fails; unknown arguments exit 2.

## Connections

- Workflows use `actions/checkout`, `actions/cache`, `actions/upload-artifact`, `actions/download-artifact`, `bazel-contrib/setup-bazel`, `oven-sh/setup-bun`, `erlef/setup-beam`, `actions/setup-node`, and `actions/setup-python`, mostly pinned by commit SHA with version comments.
- Runner selection uses repository variables `vars.CI_RUNNER` and `vars.CI_REVIEW_RUNNER`, falling back to `ubuntu-latest` or `ubuntu-24.04`; `.github/workflows/kernel.yml` uses `ubuntu-24.04` directly.
- `.github/workflows/muse-review.yml` and `.github/workflows/openwiki.yml` download a Muse binary from a lookaside manifest, compare its SHA-256 to a pinned value, and read secrets including `MUSE_AUTH_JSON`; the review workflow also reads multiple provider and bot secrets in its driver step.
- `.github/workflows/kernel.yml` downloads Bazelisk 1.31.0 from GitHub releases, verifies its SHA-256, and runs scripts under `kernel/toolchain`, Bazel, Cargo, and Elixir conformance drivers.
- `.github/workflows/host-ci.yml` depends on Elixir 1.20.5/OTP 29 via `erlef/setup-beam`, system `bubblewrap`, Mix, and Cargo toolchains across `cosmo_host` and its native crates.

## Review notes

- Check any change to pins, action SHAs, tool versions, or hashes in the same change as the corresponding version bump, especially `REVIEWER_REF`, Muse version/SHA-256, Bazelisk version/SHA-256, and the OpenWiki generator SHA.
- Check permission widening, especially job-level writes in `.github/workflows/muse-review.yml` and the `publish` job in `.github/workflows/openwiki.yml`, and whether new steps run code from a PR-controlled checkout.
- Check trigger, path-filter, concurrency, and same-repository guard changes for skipped or duplicated runs; note differing `cancel-in-progress` values across workflows.
- Check `.github/workflows/ci-podman-single-id.sh` shim generation, `GITHUB_PATH`/`GITHUB_ENV` writes, driver selection (`overlay` only with `/dev/fuse` and `fuse-overlayfs`, otherwise `vfs`), and the `install-engine` case that the usage string does not list.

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
