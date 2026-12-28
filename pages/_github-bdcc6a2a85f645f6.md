<!-- openwiki:v1 {"module":".github","sourcesHash":"2e64a8431e8cb77385480336a2669916c4c33246372a14104e4338809f6b8ba3","sourceSha":"d6e374508cbbfa202e845db963da343464897fa6","sources":[".github/ISSUE_TEMPLATE/bug_report.yml",".github/ISSUE_TEMPLATE/config.yml",".github/ISSUE_TEMPLATE/feature_request.yml",".github/actionlint.yaml",".github/dependabot.yml",".github/workflows/bazel.yml",".github/workflows/ci-podman-single-id.sh",".github/workflows/host-ci.yml",".github/workflows/kernel.yml",".github/workflows/muse-review.yml",".github/workflows/omp-sandbox.yml",".github/workflows/openwiki.yml",".github/workflows/session-provider-ci.yml"]} -->
# .github

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This module configures GitHub issue intake, automation settings, and the repository's CI, review, and wiki workflows.

## Interface

- `.github/ISSUE_TEMPLATE/bug_report.yml` defines a `bug` form with required `what`, `repro`, `expected`, and `version` fields and a required secrets checkbox; `.github/ISSUE_TEMPLATE/feature_request.yml` defines an `enhancement` form with required `user` and `scope` fields and optional `verify`.
- `.github/ISSUE_TEMPLATE/config.yml` sets `blank_issues_enabled: false` and defines Documentation and Security reports contact links.
- `.github/dependabot.yml` defines one weekly `github-actions` update for `/` with `open-pull-requests-limit: 5`.
- `.github/actionlint.yaml` declares the self-hosted runner label `omega-ci`.
- `.github/workflows/bazel.yml` runs on pull requests, pushes to `main`, and dispatch; its `bazel` job runs `bazel build //... --config=ci` and `bazel test //... --config=ci`.
- `.github/workflows/host-ci.yml` runs on pushes to `main` and pull requests; its `host` job runs Mix and Cargo checks with `cosmo_host` as the default working directory.
- `.github/workflows/kernel.yml` runs on pull requests and pushes to `main` filtered to `kernel/**`, `cosmo_host/native/cosmo_kernel/**`, and itself; its `kernel` job runs Rattle and Rust conformance commands.
- `.github/workflows/muse-review.yml` runs on `opened`, `synchronize`, and `reopened` pull requests and on dispatch with `pr_number`, `head_ref`, `head_sha`, and `head_author` inputs; its `muse-review` job invokes `src/ship/muse-ci.ts` from a reviewer checkout.
- `.github/workflows/omp-sandbox.yml`, `.github/workflows/session-provider-ci.yml` run on path-filtered pushes and pull requests; `omp-sandbox.yml` also allows dispatch.
- `.github/workflows/openwiki.yml` runs on pushes to `main` and dispatch with `max_pages`; its `build` job outputs `publishable` and its `publish` job consumes that output.
- `.github/workflows/ci-podman-single-id.sh` dispatches on `setup`, `install-shims DEST`, and `install-engine DEST`; other arguments print usage to stderr and exit 2. Its functions include `write_idmap_shim`, `install_shims`, `write_engine_shim`, `compile_fakechown`, `write_storage_conf`, `write_containers_conf`, `diagnose`, and `setup`.

## Contracts

- Most workflows set top-level `permissions: contents: read`. `muse-review.yml` adds top-level `checks: read` and `pull-requests: read`, then grants its job `contents: write`, `checks: write`, and `pull-requests: write`. `openwiki.yml` keeps `build` at `contents: read` and grants only `publish` `contents: write`.
- `bazel.yml`, `host-ci.yml`, `kernel.yml`, `muse-review.yml`, `omp-sandbox.yml`, and `session-provider-ci.yml` skip fork pull requests with `github.event.pull_request.head.repo.full_name == github.repository`; `openwiki.yml` requires `github.ref == 'refs/heads/main'`.
- `bazel.yml` fails if `git ls-files` contains `user.bazelrc` at any depth or case, if a committed rc file imports `user.bazelrc`, if `.bazelrc` contains any `import` line, or if `tools/bazel.rc` is tracked; it also fails when `MODULE.bazel.lock` is not tracked. Its artifact upload uses `if: always()` and `if-no-files-found: ignore`.
- `ci-podman-single-id.sh` runs with `set -eu`. `setup` requires `RUNNER_TEMP`, `GITHUB_ENV`, and `GITHUB_PATH`, writes shims and configs under `${RUNNER_TEMP}/podman-single-id`, appends that `bin` directory to `GITHUB_PATH`, and exits 1 after `diagnose` if `podman info` fails. The generated `newuidmap`/`newgidmap` shims write a single matching mapping or `0 <​id> 1`; `compile_fakechown` builds a shared object whose `chown`, `lchown`, `fchown`, and `fchownat` return 0.
- `host-ci.yml` runs `mix compile --warnings-as-errors`, `mix format --check-formatted`, `mix deps.unlock --check-unused`, `mix credo --only warning`, `mix deps.audit`, `mix dialyzer`, `mix sobelow --threshold medium --skip --exit medium`, `mix verify.carried`, `mix test`, four Cargo test directories, `cargo fmt --check`, and Clippy with `-D warnings`.
- `kernel.yml` downloads Bazelisk 1.31.0 over HTTPS, verifies its SHA-256 before installing it as `bazel`, and aggregates conformance failures into `status` before `exit "$status"`.
- `muse-review.yml` resolves the reviewer pin from the base branch file at the base SHA, requires the whole token to match `^[0-9a-f]{40}$`, exits 1 on resolution or extraction failure, emits `drift` when the base and local pins differ, checks caller model fallbacks against driver defaults, and runs the driver with an empty temporary `bunfig.toml`, `--env-file=/dev/null`, and `--no-install`. It writes `muse-review.json` to `.git/info/exclude`, installs `MUSE_AUTH_JSON` at mode 600 when present and fails if `muse usage` fails, and validates `QWEN_AUTH_JSON` as JSON with object `settings` and `credentials` before writing files at mode 600.
- `openwiki.yml` fetches the generator commit `cadc01fe66a4639ad4e84a52a565c769e1e61757` by OID, verifies the Muse manifest SHA-256 against `MUSE_SHA256` before download, fails when `MUSE_AUTH_JSON` is empty or `muse usage` fails, sets `publishable=true` only when the wiki CLI exit status is 0 or 1, and `publish` replaces `index.md` and `pages`, exits 0 when the staged diff is empty, otherwise commits and pushes `openwiki`.

## Connections

- Workflows check out with pinned `actions/checkout` SHAs and use pinned setup actions for Bazel, Bun, Python, Node, Beam, and Rust cache.
- `bazel.yml`, `host-ci.yml`, `omp-sandbox.yml`, and `session-provider-ci.yml` select runners via `vars.CI_RUNNER || 'ubuntu-latest'`; `muse-review.yml` and `openwiki.yml` use `vars.CI_REVIEW_RUNNER || 'ubuntu-latest'` or `'ubuntu-24.04'`; `kernel.yml` uses `ubuntu-24.04`.
- `muse-review.yml` checks out `swcstudiospace/ultrathink`, reads secrets including `MUSE_OAUTH_TOKEN`, `MUSE_AUTH_JSON`, `QWEN_AUTH_JSON`, bot App credentials, and provider keys in the review step, and reads repository variables for model overrides.
- `openwiki.yml` clones `swcstudiospace/ultrathink`, uses `MUSE_AUTH_JSON` and `github.token`, and passes the wiki between jobs as the `openwiki` artifact with one-day retention.
- `host-ci.yml` depends on Elixir 1.20.5, OTP 29, Cargo from `$HOME/.cargo/bin`, and `bubblewrap`; `session-provider-ci.yml` installs `bubblewrap` and `python3-lxml` and sets `REQUIRE_BWRAP=1` for its offline test step.

## Review notes

- Check trigger paths, branch filters, fork guards, concurrency `cancel-in-progress` values, and timeouts together; they differ per workflow.
- Check every pinned action SHA, tool version, and hash as a set, especially `REVIEWER_REF`, `MUSE_VERSION`/`MUSE_SHA256` in both `muse-review.yml` and `openwiki.yml`, and the Bazelisk version/SHA-256 in `kernel.yml`.
- In `muse-review.yml`, check that secret-bearing steps keep working directories, credential file modes, base-pin extraction, model-fallback extraction, and the `muse:no-fix` label step aligned with the driver invocation.
- In `ci-podman-single-id.sh`, check changes to shim argument parsing, `/proc/<​pid>/uid_map` and `gid_map` writes, `GITHUB_PATH`/`GITHUB_ENV` appends, storage driver selection, and the exit-2 usage path.
- In `openwiki.yml`, check the `build` to `publish` artifact handoff, the `publishable` condition, and deletion of stale pages in the publish replacement step.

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
- `.github/workflows/omp-sandbox.yml`
- `.github/workflows/openwiki.yml`
- `.github/workflows/session-provider-ci.yml`
