<!-- openwiki:v1 {"module":".github","sourcesHash":"0681b48c21f79085599e72dedf5caa889abef925da99b27c6412f419f429f61f","sourceSha":"42aef36726a086582b7e0abb13b02654452c2ba6","sources":[".github/ISSUE_TEMPLATE/bug_report.yml",".github/ISSUE_TEMPLATE/config.yml",".github/ISSUE_TEMPLATE/feature_request.yml",".github/actionlint.yaml",".github/dependabot.yml",".github/workflows/bazel.yml",".github/workflows/ci-podman-single-id.sh",".github/workflows/duet-connector-ci.yml",".github/workflows/host-ci.yml",".github/workflows/kernel.yml",".github/workflows/muse-review.yml",".github/workflows/openwiki.yml",".github/workflows/session-provider-ci.yml"]} -->
# .github

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This directory configures GitHub issue intake and defines the repository's automated build, test, review, and wiki-publishing workflows.

## Interface

- `.github/ISSUE_TEMPLATE/bug_report.yml` defines a `bug` form requiring `what`, `repro`, `expected`, `version`, and a `secrets` checkbox; `.github/ISSUE_TEMPLATE/feature_request.yml` defines an `enhancement` form requiring `user` and `scope`, with optional `verify`.
- `.github/ISSUE_TEMPLATE/config.yml` sets `blank_issues_enabled: false` and two `contact_links` to documentation and security advisories.
- `.github/dependabot.yml` declares one `github-actions` update at `/`, weekly, with `open-pull-requests-limit: 5`; `.github/actionlint.yaml` declares the self-hosted runner label `omega-ci`.
- `.github/workflows/bazel.yml` (`Bazel`), `.github/workflows/host-ci.yml` (`host-ci`), and `.github/workflows/kernel.yml` (`kernel`) run on `pull_request`, `push` to `main`, and, for `bazel.yml`, `workflow_dispatch`; `kernel.yml` and the narrower workflows below add `paths` filters.
- `.github/workflows/duet-connector-ci.yml`, `.github/workflows/session-provider-ci.yml` run path-filtered `push`/`pull_request` jobs in `duet-connector` and `session-provider`.
- `.github/workflows/muse-review.yml` (`Muse Review`) runs on `pull_request` (`opened`, `synchronize`, `reopened`) and `workflow_dispatch` with `pr_number`, `head_ref`, `head_sha`, `head_author` inputs, exposing step outputs for PR coordinates and the resolved reviewer `ref` and `drift`.
- `.github/workflows/openwiki.yml` (`OpenWiki`) runs on `push` to `main` and `workflow_dispatch` with `max_pages`, exposing build output `publishable` to its `publish` job.
- `.github/workflows/ci-podman-single-id.sh` dispatches on `$1`: `setup`, `install-shims DEST`, and `install-engine DEST`; other arguments print usage to stderr and exit `2`. Its functions include `write_idmap_shim`, `install_shims`, `write_engine_shim`, `compile_fakechown`, `write_storage_conf`, `write_containers_conf`, `diagnose`, and `setup`.

## Contracts

- Most workflows set top-level `permissions: contents: read` and repeat the same-repository guard `github.event.pull_request.head.repo.full_name == github.repository` for pull requests; `muse-review.yml` and `openwiki.yml` grant `contents: write`, `checks: write`, and `pull-requests: write` only at job or step scope shown.
- `.github/workflows/bazel.yml` exits `1` if `git ls-files` finds any `user.bazelrc` (case-insensitive basename) or `tools/bazel.rc`, if a committed rc file imports `user.bazelrc`, if `.bazelrc` contains any `import`, or if `MODULE.bazel.lock` is not tracked; it then runs `bazel build //... --config=ci` and `bazel test //... --config=ci` and always uploads `MODULE.bazel.lock`.
- `.github/workflows/ci-podman-single-id.sh` runs under `set -eu`, requires `RUNNER_TEMP`, `GITHUB_ENV`, and `GITHUB_PATH` in `setup`, writes `newuidmap`/`newgidmap` shims that select a single-ID mapping or default to `0 $mine 1`, writes `podman`/`docker` shims executing `/usr/bin/podman`, compiles `ci-fakechown.so` with `gcc -shared -fPIC -nostdlib`, chooses `overlay` only when `/dev/fuse` and `/usr/bin/fuse-overlayfs` exist (otherwise `vfs`), and exits `1` via `diagnose` when `podman info` fails.
- `.github/workflows/muse-review.yml` fails before review when PR coordinates are empty, the base SHA cannot be resolved, the base `.github/workflows/muse-review.yml` cannot be read, its `REVIEWER_REF` token is not exactly 40 hex characters, the model-fallback extraction mismatches, Muse credentials fail `muse usage` after installation, or the Muse manifest SHA does not match `MUSE_SHA256`.
- `.github/workflows/openwiki.yml` runs `build` only when `github.ref == 'refs/heads/main'`, sets `publishable=true` only for generator exit codes `0` or `1`, and runs `publish` only when not cancelled and `publishable == 'true'`.

## Connections

- Workflows check out with pinned `actions/checkout` SHAs and use pinned `setup-bazel`, `setup-node`, `setup-beam`, `setup-bun`, `setup-python`, `cache`, `upload-artifact`, and `download-artifact` actions, plus runner variables `vars.CI_RUNNER` and `vars.CI_REVIEW_RUNNER` with `ubuntu-latest` or `ubuntu-24.04` fallbacks.
- `.github/workflows/muse-review.yml` and `.github/workflows/openwiki.yml` fetch external reviewer/generator source from `swcstudiospace/ultrathink`, download a pinned Muse binary from `lookaside.facebook.com`, and read secrets including `MUSE_OAUTH_TOKEN`, `MUSE_AUTH_JSON`, `MUSE_BOT_APP_ID`, `MUSE_BOT_PRIVATE_KEY`, provider API keys, and `MUSE_PANEL_SECRET`.
- `.github/workflows/host-ci.yml` drives `mix` and `cargo` under `cosmo_host`; `.github/workflows/kernel.yml` drives `kernel/toolchain/*`, Bazel, and conformance files under `kernel/conformance`; `.github/workflows/ci-podman-single-id.sh` depends on `/usr/bin/podman`, `gcc`, `/proc/self/status`, `/etc/subuid`, and `/etc/subgid`.

## Review notes

- Check any expansion of `permissions`, removal of the same-repository guard, change to `concurrency` `cancel-in-progress`, or new `workflow_dispatch` inputs, and confirm triggers and `paths` still match the named directories.
- When bumping pinned action SHAs, `REVIEWER_REF`, `BAZELISK_VERSION`/`BAZELISK_SHA256`, `MUSE_VERSION`/`MUSE_SHA256`, or the OpenWiki generator SHA, verify every duplicated pin in the same file and any companion fallback values are updated together.
- For `.github/workflows/ci-podman-single-id.sh`, exercise each dispatch form and the missing-destination and missing-environment failure paths; for issue templates, verify required fields and labels remain consistent with triage expectations.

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
