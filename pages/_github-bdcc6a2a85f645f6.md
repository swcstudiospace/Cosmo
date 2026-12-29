<!-- openwiki:v1 {"module":".github","sourcesHash":"3c1e2eb8c94f84f2171f1169534e9851eb49e2b217518b3953ab1a08c26ca096","sourceSha":"6f1bd2707f04a6300d4ab670a986961aae9d59ff","sources":[".github/ISSUE_TEMPLATE/bug_report.yml",".github/ISSUE_TEMPLATE/config.yml",".github/ISSUE_TEMPLATE/feature_request.yml",".github/actionlint.yaml",".github/dependabot.yml",".github/workflows/bazel.yml",".github/workflows/ci-podman-single-id.sh",".github/workflows/host-ci.yml",".github/workflows/kernel.yml",".github/workflows/muse-review.yml",".github/workflows/omp-sandbox.yml",".github/workflows/openwiki.yml",".github/workflows/session-provider-ci.yml"]} -->
# .github

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This directory configures GitHub issue intake, automation checks, and all CI, review, and wiki workflows for the repository.

## Interface

- `.github/ISSUE_TEMPLATE/bug_report.yml`, `.github/ISSUE_TEMPLATE/feature_request.yml`, and `.github/ISSUE_TEMPLATE/config.yml` define the issue forms and chooser links GitHub presents; `config.yml` sets `blank_issues_enabled: false`.
- `.github/workflows/bazel.yml` (on `pull_request`, `push` to `main`, `workflow_dispatch`), `.github/workflows/host-ci.yml` (`push` to `main`, `pull_request`), and `.github/workflows/session-provider-ci.yml` (path-filtered `push`/`pull_request`) are the unfiltered or lightly filtered gates.
- `.github/workflows/kernel.yml` and `.github/workflows/omp-sandbox.yml` run only when their listed paths change (plus `workflow_dispatch` for the latter).
- `.github/workflows/muse-review.yml` runs on `pull_request` (`opened`, `synchronize`, `reopened`) or `workflow_dispatch` with `pr_number`, `head_ref`, `head_sha`, `head_author` inputs, and posts outputs `number`, `ref`, `sha`, `author` from its resolve step and `ref`, `drift` from its reviewer step.
- `.github/workflows/openwiki.yml` runs on `push` to `main` or `workflow_dispatch` with `max_pages` (default `"30"`), exporting `publishable` from the `build` job to `publish`.
- `.github/workflows/ci-podman-single-id.sh` dispatches on `$1`: `setup`, `install-shims DEST`, `install-engine DEST`; any other value prints usage to stderr and exits 2.

## Contracts

- Most jobs skip fork pull requests with `github.event.pull_request.head.repo.full_name == github.repository`, and top-level `permissions` are `contents: read` except where a job widens them.
- `.github/workflows/bazel.yml` fails if `git ls-files` contains `user.bazelrc` (case-insensitive, any depth) or `tools/bazel.rc`, if a committed `*.bazelrc` imports `user.bazelrc`, or if `.bazelrc` has any `import` line; it also fails if `MODULE.bazel.lock` is not tracked, then runs `bazel build //... --config=ci` and `bazel test //... --config=ci`.
- `.github/workflows/kernel.yml` verifies a pinned Bazelisk download against `BAZELISK_SHA256` with `sha256sum -c -` before installing it, and aggregates conformance failures into `status` before exiting.
- `.github/workflows/muse-review.yml` reads the reviewer pin from the base branch's `.github/workflows/muse-review.yml` via `gh api`, requires the token after `REVIEWER_REF:` to match `^[0-9a-f]{40}$`, and exits 1 on any resolution failure with no fallback to the local pin; it also exits 1 if extracted driver model defaults and caller fallbacks differ, materialises credential files at mode `0600`, and its `build`-gating step in `.github/workflows/openwiki.yml` sets `publishable=true` only for generator exit codes 0 or 1.
- `.github/workflows/ci-podman-single-id.sh` requires `RUNNER_TEMP`, `GITHUB_ENV`, and `GITHUB_PATH` via `${var:?}`, writes `newuidmap`/`newgidmap` shims that select only a single-ID mapping, compiles a shared library whose `chown`/`lchown`/`fchown`/`fchownat` always return 0, and exits 1 if `podman info` fails.
- `.github/workflows/host-ci.yml` sequences `mix compile --warnings-as-errors`, format and unused-lock checks, Credo, `mix deps.audit`, Dialyzer, Sobelow, Rust binary builds, `mix verify.carried`, `mix test`, and per-crate `cargo test` and `cargo clippy -- -D warnings`.

## Connections

- Workflows consume repository variables `CI_RUNNER` and `CI_REVIEW_RUNNER` for `runs-on`, and secrets including `MUSE_OAUTH_TOKEN`, `MUSE_AUTH_JSON`, `QWEN_AUTH_JSON`, `MUSE_BOT_APP_ID`, `MUSE_BOT_PRIVATE_KEY`, `ANTHROPIC_API_KEY`, `DEEPSEEK_API_KEY`, `OPENROUTER_API_KEY`, `SUBSTRATE_URL`, `SUBSTRATE_TOKEN`, and `MUSE_PANEL_SECRET`.
- Actions and tools are pinned by full SHA or version: `actions/checkout`, `actions/cache`, `actions/upload-artifact`, `actions/download-artifact`, `bazel-contrib/setup-bazel`, `erlef/setup-beam`, `oven-sh/setup-bun`, `actions/setup-python`, `actions/setup-node`, `Swatinem/rust-cache`, Bun `1.4.0`, Muse `1.4.18-R8587.1` with a manifest SHA-256 check, and Qwen `0.28.6`.
- `.github/workflows/muse-review.yml` and `.github/workflows/openwiki.yml` fetch code from `swcstudiospace/ultrathink` at pinned refs; `.github/dependabot.yml` watches only `github-actions` weekly with `open-pull-requests-limit: 5`; `.github/actionlint.yaml` declares the `omega-ci` self-hosted runner label.

## Review notes

- Check any change to `runs-on`, `permissions`, concurrency `cancel-in-progress`, or the fork-PR `if:` guards, as these alter who executes code and with what token.
- When bumping `REVIEWER_REF` in `.github/workflows/muse-review.yml`, verify the model fallback strings still equal the pinned driver's defaults, and keep `MUSE_VERSION`/`MUSE_SHA256` in sync with `.github/workflows/openwiki.yml`.
- For path-filtered workflows, confirm new source directories are added to both `push` and `pull_request` `paths:` lists or the gate will silently not run.
- Treat edits to `.github/workflows/ci-podman-single-id.sh` shim generation, the fake-chown source, and the storage/containers config writers as changes to what container builds actually execute.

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
