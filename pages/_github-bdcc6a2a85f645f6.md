<!-- openwiki:v1 {"module":".github","sourcesHash":"4813dcc13f0aee90205b89c0be8d5baf7a200a97fa91ff26391d42c723a517f1","sourceSha":"d672e71cc6e3c643c9761c428a43cf61af5c625a","sources":[".github/ISSUE_TEMPLATE/bug_report.yml",".github/ISSUE_TEMPLATE/config.yml",".github/ISSUE_TEMPLATE/feature_request.yml",".github/actionlint.yaml",".github/dependabot.yml",".github/workflows/bazel.yml",".github/workflows/ci-podman-single-id.sh",".github/workflows/duet-connector-ci.yml",".github/workflows/host-ci.yml",".github/workflows/kernel.yml",".github/workflows/muse-review.yml",".github/workflows/openwiki.yml",".github/workflows/session-provider-ci.yml"]} -->
# .github

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This directory configures GitHub issue intake, dependency updates, linting, and all CI, review, and wiki-publishing automation for the repository.

## Interface

- Issue forms: `.github/ISSUE_TEMPLATE/bug_report.yml` (label `bug`) and `.github/ISSUE_TEMPLATE/feature_request.yml` (label `enhancement`); `.github/ISSUE_TEMPLATE/config.yml` disables blank issues and defines two contact links.
- Automation config: `.github/dependabot.yml` watches the `github-actions` ecosystem weekly; `.github/actionlint.yaml` registers the `omega-ci` self-hosted runner label.
- Workflows: `.github/workflows/bazel.yml` (`Bazel`), `.github/workflows/duet-connector-ci.yml` (`duet-connector-ci`), `.github/workflows/host-ci.yml` (`host-ci`), `.github/workflows/kernel.yml` (`kernel`), `.github/workflows/muse-review.yml` (`Muse Review`, also `workflow_dispatch` with `pr_number`/`head_ref`/`head_sha`/`head_author`), `.github/workflows/openwiki.yml` (`OpenWiki`, also `workflow_dispatch` with `max_pages`), and `.github/workflows/session-provider-ci.yml` (`session-provider-ci`). Most trigger on `push` to `main` and/or `pull_request`, several path-filtered.
- Script: `.github/workflows/ci-podman-single-id.sh` dispatches `setup`, `install-shims DEST`, and `install-engine DEST`; any other argument prints usage to stderr and exits 2. No workflow shown invokes it.

## Contracts

- `.github/workflows/bazel.yml`, `.github/workflows/duet-connector-ci.yml`, `.github/workflows/host-ci.yml`, `.github/workflows/kernel.yml`, and `.github/workflows/session-provider-ci.yml` skip fork pull requests via a same-repository `if:` guard, and set top-level `permissions: contents: read` (except `session-provider-ci.yml`, which sets it without a job-level override).
- `.github/workflows/bazel.yml` fails if any committed file's basename case-insensitively equals `user.bazelrc`, if a committed `*.bazelrc`/`.bazelrc` imports `user.bazelrc`, if the root `.bazelrc` has any `import` line, if `tools/bazel.rc` is committed, or if `MODULE.bazel.lock` is not tracked; it then runs `bazel build //... --config=ci` and `bazel test //... --config=ci` and always uploads the lockfile artifact.
- `.github/workflows/muse-review.yml` resolves the reviewer pin from the base branch's `.github/workflows/muse-review.yml` at the PR base SHA via `gh api`, requires the extracted token to match `^[0-9a-f]{40}$`, and exits 1 on any resolution failure with no fallback to the local `REVIEWER_REF`. It verifies caller model fallbacks against constants extracted from the pinned driver source and exits 1 on mismatch or extraction failure. Its job grants `contents: write`, `checks: write`, `pull-requests: write` under a read-only top level, queues runs per PR with `cancel-in-progress: false`, posts the `muse:no-fix` label, then runs the pinned driver's `src/ship/muse-ci.ts`.
- `.github/workflows/openwiki.yml` splits work: `build` holds `contents: read`, runs only when `github.ref == 'refs/heads/main'`, and sets `publishable=true` only for generator exit codes 0 or 1; `publish` needs `build`, requires `publishable == 'true'`, holds `contents: write`, and performs no checkout.
- `.github/workflows/ci-podman-single-id.sh` under `setup` requires `RUNNER_TEMP`, `GITHUB_ENV`, and `GITHUB_PATH`, writes `newuidmap`/`newgidmap` shims that write a single-ID map, compiles a shared library whose `chown`/`lchown`/`fchown`/`fchownat` return 0, selects `vfs` storage or `overlay` with `fuse-overlayfs` when `/dev/fuse` and the binary exist, exports `BUILDAH_ISOLATION=chroot`, and exits 1 if `podman info` fails.

## Connections

- Runner selection reads repository variables `vars.CI_RUNNER` (falling back to `ubuntu-latest`) and `vars.CI_REVIEW_RUNNER` (falling back to `ubuntu-24.04` or `ubuntu-latest`); `.github/workflows/kernel.yml` hardcodes `ubuntu-24.04`.
- External checkouts: `.github/workflows/muse-review.yml` and `.github/workflows/openwiki.yml` fetch `swcstudiospace/ultrathink` at pinned SHAs; both download a Muse binary from a lookaside manifest and compare its SHA-256 against a pinned value; `.github/workflows/kernel.yml` downloads Bazelisk 1.31.0 and verifies a pinned SHA-256.
- Secrets consumed include `MUSE_OAUTH_TOKEN`, `MUSE_AUTH_JSON`, `MUSE_BOT_APP_ID`, `MUSE_BOT_PRIVATE_KEY`, `QWEN_AUTH_JSON`, `ANTHROPIC_API_KEY`, `DEEPSEEK_API_KEY`, `OPENROUTER_API_KEY`, `SUBSTRATE_URL`, `SUBSTRATE_TOKEN`, and `MUSE_PANEL_SECRET` in `.github/workflows/muse-review.yml`, and `MUSE_AUTH_JSON` in `.github/workflows/openwiki.yml`.
- Toolchains invoked: Bazel, Elixir/OTP via `erlef/setup-beam` plus Cargo in `.github/workflows/host-ci.yml`, Bun 1.4.0, Node 22, Python, and `qemu`-conditional Elixir conformance runs in `.github/workflows/kernel.yml`.

## Review notes

- Check any change to `permissions`, the same-repository guards, or `concurrency` in every workflow, especially the write grants confined to the `muse-review` job and the `openwiki` `publish` job.
- When `REVIEWER_REF` in `.github/workflows/muse-review.yml` changes, verify the model-fallback strings still match the new driver's defaults and that the base-branch resolution step is untouched.
- Verify pinned action SHAs, the Bazelisk and Muse SHA-256 values, and the OpenWiki generator SHA are bumped deliberately and consistently across `.github/workflows/muse-review.yml` and `.github/workflows/openwiki.yml`.
- In `.github/workflows/bazel.yml`, re-test the `user.bazelrc`/`tools/bazel.rc` refusal checks against case variants and new rc files; in `.github/workflows/ci-podman-single-id.sh`, re-test the shim argument parsing in `install-shims` mode in isolation from `setup`.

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
