<!-- openwiki:v1 {"module":".github","sourcesHash":"c6096441648db81ae930053cae3a4ea6d5acd40863e3dc54749bc79cf817ffc2","sourceSha":"d07b16251246089e8074fd8cd4f1ab02886ee927","sources":[".github/ISSUE_TEMPLATE/bug_report.yml",".github/ISSUE_TEMPLATE/config.yml",".github/ISSUE_TEMPLATE/feature_request.yml",".github/actionlint.yaml",".github/dependabot.yml",".github/workflows/bazel.yml",".github/workflows/ci-podman-single-id.sh",".github/workflows/console-ci.yml",".github/workflows/console-sdk-anchor.yml",".github/workflows/host-ci.yml",".github/workflows/kernel.yml",".github/workflows/muse-review.yml",".github/workflows/omp-sandbox.yml",".github/workflows/openwiki.yml",".github/workflows/session-provider-ci.yml"]} -->
# .github

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of the codebase configures GitHub issue intake, dependency updates, workflow linting, and the CI, review, and wiki automation for Cosmo.

## Interface

- `.github/ISSUE_TEMPLATE/bug_report.yml` collects required fields `what`, `repro`, `expected`, `version`, and a required `secrets` checkbox, applying the `bug` label. `.github/ISSUE_TEMPLATE/feature_request.yml` collects required `user` and `scope` and optional `verify`, applying `enhancement`.
- `.github/ISSUE_TEMPLATE/config.yml` sets `blank_issues_enabled: false` and provides contact links for documentation and security advisories.
- `.github/dependabot.yml` defines one weekly `github-actions` update for directory `/` with `open-pull-requests-limit: 5`. `.github/actionlint.yaml` declares `omega-ci` as a self-hosted runner label.
- `.github/workflows/bazel.yml` job `bazel`, `.github/workflows/console-ci.yml` job `console`, `.github/workflows/console-sdk-anchor.yml` job `anchor`, `.github/workflows/host-ci.yml` job `host`, `.github/workflows/kernel.yml` job `kernel`, `.github/workflows/omp-sandbox.yml` job `rust`, `.github/workflows/session-provider-ci.yml` job `session-provider`, `.github/workflows/muse-review.yml` job `muse-review`, and `.github/workflows/openwiki.yml` jobs `build` and `publish` are invoked by their `on:` triggers for pull requests, pushes to `main`, `pull_request_target`, or `workflow_dispatch` as written in each file.
- `.github/workflows/ci-podman-single-id.sh` exposes `setup`, `install-shims DEST`, and `install-engine DEST`; other arguments print usage and exit 2.

## Contracts

- Most jobs set top-level `permissions: contents: read`; `.github/workflows/muse-review.yml` and the `publish` job in `.github/workflows/openwiki.yml` grant job-level write permissions. Several jobs skip fork pull requests with `github.event.pull_request.head.repo.full_name == github.repository`.
- `.github/workflows/bazel.yml` exits 1 if `git ls-files` finds any `user.bazelrc` or `tools/bazel.rc`, if a committed rc file imports `user.bazelrc`, or if `.bazelrc` contains any import line; it also exits 1 unless `MODULE.bazel.lock` is tracked, then runs `bazel build //... --config=ci` and `bazel test //... --config=ci`.
- `.github/workflows/console-sdk-anchor.yml` checks out the base branch into `base`, checks out only `console/vendor` from the PR into `pr`, and runs `node base/console/scripts/verify-sdk-anchor.mjs` against the PR tarball and base-branch pin files.
- `.github/workflows/muse-review.yml` resolves `REVIEWER_REF` from the base branch file via `gh api`, requires a whole-token 40-hex match, exits 1 on resolution or validation failure, sanitizes the local pin to `invalid` unless it is 40-hex, and reports drift as an output. It verifies caller model fallbacks against the pinned driver file and exits 1 on extraction or mismatch.
- `.github/workflows/ci-podman-single-id.sh` requires `RUNNER_TEMP`, `GITHUB_ENV`, and `GITHUB_PATH` for `setup`, writes `newuidmap`/`newgidmap` shims selecting a single-ID mapping, writes storage and containers config under `RUNNER_TEMP`, and exits 1 with `diagnose` output if `podman info` fails.
- `.github/workflows/openwiki.yml` runs `build` only when `github.ref == 'refs/heads/main'`; `publish` runs only when `needs.build.outputs.publishable == 'true'` and performs no checkout.
- `.github/workflows/host-ci.yml` runs `mix compile --warnings-as-errors`, format, lockfile, Credo, audit, Dialyzer, Sobelow, `mix test`, three `cargo test` invocations, and Clippy with `-D warnings`.

## Connections

- Workflows depend on pinned `actions/checkout`, `actions/cache`, `actions/upload-artifact`, `actions/download-artifact`, `bazel-contrib/setup-bazel`, `erlef/setup-beam`, `oven-sh/setup-bun`, `actions/setup-python`, `actions/setup-node`, and `Swatinem/rust-cache` steps, plus repository variables `CI_RUNNER` and `CI_REVIEW_RUNNER`.
- Jobs call in-repo paths including `console/scripts/verify-vendor-sdk.mjs`, `console/scripts/verify-sdk-anchor.mjs`, `kernel/toolchain/fetch-rattle.sh`, `kernel/toolchain/test.sh`, `cosmo_host/`, and `session-provider/tests/`.
- `.github/workflows/muse-review.yml` and `.github/workflows/openwiki.yml` fetch a pinned Muse binary manifest, check `MUSE_SHA256`, check out or clone `swcstudiospace/ultrathink` at a pinned ref or SHA, and read secrets including `MUSE_AUTH_JSON`, `MUSE_OAUTH_TOKEN`, and provider keys.
- `.github/workflows/ci-podman-single-id.sh` invokes `/usr/bin/podman`, `gcc`, and standard `/proc` files.

## Review notes

- Check any change to triggers, `paths:`, concurrency, timeouts, or the fork guard against the jobs that execute pull-request code.
- Check permission widening, `persist-credentials`, secret scoping, and any step that runs code from a PR checkout, especially in `.github/workflows/console-sdk-anchor.yml`, `.github/workflows/muse-review.yml`, and `.github/workflows/openwiki.yml`.
- When pins change, check paired values stay together: action SHAs, `BAZELISK_SHA256`, `MUSE_VERSION` with `MUSE_SHA256`, `REVIEWER_REF` with model fallbacks, Bun, Elixir/OTP, and toolchain versions.
- Check path filters still match moved directories, and that new ecosystems or runner labels are added to `.github/dependabot.yml` and `.github/actionlint.yaml` only where the code requires them.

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
