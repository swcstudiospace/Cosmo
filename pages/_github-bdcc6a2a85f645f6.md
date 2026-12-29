<!-- openwiki:v1 {"module":".github","sourcesHash":"02ed06d7ecdf9529942aa5da56102aa6785af9207ef1c7c9fff5d7e712df094e","sourceSha":"323646546a5a314d861b41bdd7855208307e0e21","sources":[".github/ISSUE_TEMPLATE/bug_report.yml",".github/ISSUE_TEMPLATE/config.yml",".github/ISSUE_TEMPLATE/feature_request.yml",".github/actionlint.yaml",".github/dependabot.yml",".github/workflows/bazel.yml",".github/workflows/ci-podman-single-id.sh",".github/workflows/host-ci.yml",".github/workflows/kernel.yml",".github/workflows/muse-review.yml",".github/workflows/openwiki.yml",".github/workflows/session-provider-ci.yml"]} -->
# .github

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of the codebase configures GitHub issue intake, automated dependency updates, lint configuration, and the CI, review, and wiki workflows for the repository.

## Interface (exported names and what calls them)

- `.github/ISSUE_TEMPLATE/bug_report.yml` defines the `Bug report` form, labelled `bug`, with required `what`, `repro`, `expected`, and `version` fields and a required secrets checkbox. `.github/ISSUE_TEMPLATE/feature_request.yml` defines the `Feature request` form, labelled `enhancement`, with required `user` and `scope` fields and an optional `verify` field. `.github/ISSUE_TEMPLATE/config.yml` sets `blank_issues_enabled: false` and provides contact links for Documentation and Security reports.
- `.github/dependabot.yml` configures Dependabot version 2 for the `github-actions` ecosystem at `/`, weekly, with `open-pull-requests-limit: 5`. `.github/actionlint.yaml` declares the self-hosted runner label `omega-ci` for actionlint.
- `.github/workflows/bazel.yml` (`Bazel`) runs on pull requests, pushes to `main`, and `workflow_dispatch`. `.github/workflows/host-ci.yml` (`host-ci`) runs on pushes to `main` and pull requests. `.github/workflows/kernel.yml` (`kernel`) and `.github/workflows/session-provider-ci.yml` (`session-provider-ci`) run only when their listed paths change. `.github/workflows/muse-review.yml` (`Muse Review`) runs on pull-request `opened`/`synchronize`/`reopened` and on `workflow_dispatch` with `pr_number` and optional head inputs. `.github/workflows/openwiki.yml` (`OpenWiki`) runs on pushes to `main` and on `workflow_dispatch` with optional `max_pages` (default `"30"`).
- `.github/workflows/ci-podman-single-id.sh` dispatches on its first argument: `setup`, `install-shims DEST`, and `install-engine DEST` are handled in the `case`, while its usage string lists only `setup | install-shims DEST`. No workflow in the given source invokes it.

## Contracts (invariants and failure behaviour the code enforces)

- Most workflows declare top-level `permissions: contents: read`. In `.github/workflows/muse-review.yml` the job escalates to `contents: write`, `checks: write`, and `pull-requests: write`; in `.github/workflows/openwiki.yml` only the `publish` job has `contents: write`, and it performs no checkout.
- `.github/workflows/bazel.yml`, `.github/workflows/host-ci.yml`, `.github/workflows/kernel.yml`, `.github/workflows/muse-review.yml`, and `.github/workflows/session-provider-ci.yml` skip pull-request jobs unless `github.event.pull_request.head.repo.full_name == github.repository`.
- `.github/workflows/bazel.yml` exits 1 if `git ls-files` contains a file whose basename is `user.bazelrc` in any letter case, if a committed `*.bazelrc`/`.bazelrc` imports `user.bazelrc`, if the committed `.bazelrc` has any `import`/`try-import` line, or if `tools/bazel.rc` is committed. It also exits 1 unless `MODULE.bazel.lock` is committed, then runs `bazel build //... --config=ci` and `bazel test //... --config=ci`.
- `.github/workflows/kernel.yml` downloads a pinned Bazelisk 1.31.0, verifies its SHA-256, then runs `toolchain/fetch-rattle.sh`, `toolchain/use-release-rattle.sh`, and `toolchain/test.sh` under `kernel/`, builds Rattle and Rust port binaries, and runs the same conformance files against both, exiting with the accumulated status.
- `.github/workflows/host-ci.yml` runs, in `cosmo_host`, `mix compile --warnings-as-errors`, `mix format --check-formatted`, `mix deps.unlock --check-unused`, `mix credo --only warning`, `mix deps.audit`, `mix dialyzer`, `mix sobelow --threshold medium --skip --exit medium`, `mix verify.carried`, `mix test`, several `cargo test` invocations (one repeated with `COSMO_TEST_NO_OPENAT2=1`), `cargo fmt --check`, and `cargo clippy --all-targets -- -D warnings` across five crates.
- `.github/workflows/muse-review.yml` resolves the reviewer pin from the PR base branch: it exits 1 if the base SHA, the base `.github/workflows/muse-review.yml`, or a whole-token 40-hex `REVIEWER_REF` cannot be obtained, with no fallback to the local pin. It exits 1 if caller model fallbacks differ from the pinned driver's defaults, and verifies the Muse manifest SHA-256 against the pinned `MUSE_SHA256` before downloading. It adds the `muse:no-fix` label to the PR, then runs the reviewer driver with an empty bunfig, `--env-file=/dev/null`, and `--no-install`.
- `.github/workflows/openwiki.yml` runs its `build` job only when `github.ref == 'refs/heads/main'`, sets `publishable=true` only when the generator exit status is 0 or 1, and gates artifact upload and the `publish` job on that output. The publish step replaces `index.md` and `pages`, and exits 0 without committing when the staged diff is empty. Muse credentials are removed with `if: always()`.
- `.github/workflows/ci-podman-single-id.sh` under `setup` requires `RUNNER_TEMP`, `GITHUB_ENV`, and `GITHUB_PATH` via `${VAR:?...}`, writes `newuidmap`/`newgidmap`/`docker`/`podman` shims at mode 0755, compiles a `ci-fakechown.so`, selects `overlay` with `/usr/bin/fuse-overlayfs` only if `/dev/fuse` is a character device and the binary is executable (otherwise `vfs`), appends entries to `GITHUB_PATH` and `GITHUB_ENV`, and exits 1 via `diagnose` if `podman info` fails. Unknown arguments exit 2.

## Connections (what it depends on)

- Pinned third-party actions by full SHA, including `actions/checkout`, `bazel-contrib/setup-bazel`, `erlef/setup-beam` (Elixir 1.20.5 / OTP 29), `oven-sh/setup-bun` (Bun 1.4.0), `actions/setup-python` (3.10), `actions/setup-node` (22.x), `actions/cache`, `actions/upload-artifact`, and `actions/download-artifact`.
- External repositories and services: `swcstudiospace/ultrathink` (reviewer source at a resolved ref, and the OpenWiki generator at a pinned commit), the Muse binary manifest endpoint, `gh` CLI and GitHub API calls, and repository variables `CI_RUNNER`, `CI_REVIEW_RUNNER`, and model-override variables with literal fallbacks.
- In-repository paths: `cosmo_host` and its `native/` crates, `kernel/` and `cosmo_host/native/cosmo_kernel`, `session-provider/` and its `tests/xml_hook_unit_test.py` and `tests/offline_test.py`, plus `MODULE.bazel.lock` and `.bazelrc` at the root.

## Review notes (what to check when it changes)

- Any change to pinned action SHAs, `REVIEWER_REF`, `MUSE_VERSION`/`MUSE_SHA256`, Bazelisk version/SHA, or model fallback strings, since several files must stay in step and some checks compare them at run time.
- Any widening of `permissions`, removal of the same-repository pull-request guard, or change to `concurrency` groups, `cancel-in-progress`, or timeouts.
- Changes to path filters in `.github/workflows/kernel.yml` and `.github/workflows/session-provider-ci.yml`, which decide whether those jobs run at all.
- Changes to the `user.bazelrc`/`tools/bazel.rc` refusal logic, the lockfile check, or the `--config=ci` build/test commands in `.github/workflows/bazel.yml`.
- Changes to `.github/workflows/ci-podman-single-id.sh` shim generation, `PATH`/`GITHUB_ENV` writes, storage-driver selection, or the `setup` argument handling, including the mismatch between handled arguments and the usage string.
- Additions to `.github/dependabot.yml` ecosystems, changes to required fields in the issue templates, or edits to `blank_issues_enabled` and the contact links.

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
- `.github/workflows/openwiki.yml`
- `.github/workflows/session-provider-ci.yml`
