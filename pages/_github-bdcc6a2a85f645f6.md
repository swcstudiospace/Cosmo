<!-- openwiki:v1 {"module":".github","sourcesHash":"8a24af32c0cc2fb4332bacdcd3045e5844a4f93f842be5ebc50a0bdbc26ec015","sourceSha":"a0813389ea11e980ab5ae2062b95bbb45b9dd73a","sources":[".github/ISSUE_TEMPLATE/bug_report.yml",".github/ISSUE_TEMPLATE/config.yml",".github/ISSUE_TEMPLATE/feature_request.yml",".github/actionlint.yaml",".github/dependabot.yml",".github/workflows/bazel.yml",".github/workflows/ci-podman-single-id.sh",".github/workflows/duet-connector-ci.yml",".github/workflows/host-ci.yml",".github/workflows/kernel.yml",".github/workflows/muse-review.yml",".github/workflows/openwiki.yml",".github/workflows/session-provider-ci.yml"]} -->
# .github

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of the codebase configures GitHub issue intake, dependency updates, linting, and all continuous-integration and automated-review workflows.

## Interface

- `.github/ISSUE_TEMPLATE/bug_report.yml`, `.github/ISSUE_TEMPLATE/feature_request.yml`, and `.github/ISSUE_TEMPLATE/config.yml` define GitHub issue forms and external contact links; blank issues are disabled in the latter.
- `.github/workflows/bazel.yml` exports the `Bazel` workflow, triggered by pull requests, pushes to `main`, and manual dispatch.
- `.github/workflows/host-ci.yml`, `.github/workflows/duet-connector-ci.yml`, `.github/workflows/session-provider-ci.yml`, and `.github/workflows/kernel.yml` export path- or branch-filtered CI workflows for `cosmo_host/`, `duet-connector/`, `session-provider/`, and `kernel/` changes.
- `.github/workflows/muse-review.yml` exports `Muse Review` for pull-request events and manual dispatch with `pr_number`, `head_ref`, `head_sha`, and `head_author` inputs.
- `.github/workflows/openwiki.yml` exports `OpenWiki` for pushes to `main` and manual dispatch with a `max_pages` input.
- `.github/workflows/ci-podman-single-id.sh` provides a shell entry point dispatching on `setup`, `install-shims DEST`, and `install-engine DEST`, with other arguments exiting `2`.
- `.github/dependabot.yml` and `.github/actionlint.yaml` configure Dependabot and actionlint respectively and are consumed by those external tools.

## Contracts

- Most workflows set top-level `permissions: contents: read`; `.github/workflows/muse-review.yml` elevates only its job to `contents: write`, `checks: write`, and `pull-requests: write`, and `.github/workflows/openwiki.yml` elevates only its `publish` job to `contents: write`.
- Bazel, host, duet-connector, session-provider, kernel, and muse-review jobs skip fork pull requests by comparing `github.event.pull_request.head.repo.full_name` with `github.repository`.
- `.github/workflows/bazel.yml` fails the job if any tracked file is named `user.bazelrc` in any case, if a tracked rc file imports `user.bazelrc`, if `.bazelrc` contains any import, if `tools/bazel.rc` is tracked, or if `MODULE.bazel.lock` is not tracked.
- `.github/workflows/muse-review.yml` resolves the reviewer pin from the base branch's `.github/workflows/muse-review.yml` at the base SHA, requires the extracted token to match `^[0-9a-f]{40}$`, and exits `1` on resolution or format failure; the executing file's `REVIEWER_REF` is used only for drift output and local pin validation.
- That workflow also verifies the Muse manifest SHA against `MUSE_SHA256` before download, re-verifies the downloaded file with `sha256sum`, and fails if caller model fallbacks extracted from the workflow differ from defaults extracted from the pinned driver's `src/review/api-providers.ts`.
- `.github/workflows/openwiki.yml` runs its `build` job only on `refs/heads/main`, marks output `publishable` only for generator exit codes `0` or `1`, and gates artifact upload and the `publish` job on that output.
- Issue templates mark most fields `required: true`, including the secrets checkbox in the bug report; the feature template's verification field is `required: false`.

## Connections

- Workflows depend on repository variables `vars.CI_RUNNER`, `vars.CI_REVIEW_RUNNER`, `vars.ULTRATHINK_CLAUDE_REVIEW_MODEL`, `vars.ULTRATHINK_DEEPSEEK_REVIEW_MODEL`, and `vars.ULTRATHINK_OPENROUTER_MODEL`, and on pinned third-party actions for checkout, Node, Python, Bun, Bazel, and Erlang/Elixir setup.
- `.github/workflows/muse-review.yml` and `.github/workflows/openwiki.yml` check out or clone `swcstudiospace/ultrathink` at pinned commits, download a Muse binary from `lookaside.facebook.com`, and consume secrets including `MUSE_AUTH_JSON`, `MUSE_OAUTH_TOKEN`, `MUSE_BOT_APP_ID`, `MUSE_BOT_PRIVATE_KEY`, provider API keys, `SUBSTRATE_URL`, `SUBSTRATE_TOKEN`, and `MUSE_PANEL_SECRET`.
- `.github/workflows/kernel.yml` downloads Bazelisk `1.31.0` from GitHub releases and verifies it against a pinned SHA-256 before use.
- `.github/workflows/ci-podman-single-id.sh` writes `newuidmap`/`newgidmap` shims, `podman`/`docker` shims exec'ing `/usr/bin/podman`, storage and containers config under `$RUNNER_TEMP`, and appends to `$GITHUB_PATH` and `$GITHUB_ENV`; it requires `RUNNER_TEMP`, `GITHUB_ENV`, and `GITHUB_PATH` for `setup`.
- `.github/actionlint.yaml` declares the self-hosted runner label `omega-ci`; workflows otherwise select runners via the variables above or literal `ubuntu-latest`, `ubuntu-24.04` values shown in each file.

## Review notes

- Check any permission widening, secret added to a step environment, or removal of the same-repository pull-request guard, especially in `.github/workflows/muse-review.yml` and the `publish` job of `.github/workflows/openwiki.yml`.
- Check pinned action SHAs, `REVIEWER_REF`, Muse version/SHA pairs, Bazelisk version/SHA, and model fallback strings move together when any one is bumped.
- Check trigger `paths:` filters still cover every directory a workflow builds or tests, and that concurrency groups still serialize jobs that push commits or branches.
- Re-run the affected workflow's own steps locally where possible, including the Bazel rc/lockfile guards, the base-pin extraction, and `.github/workflows/ci-podman-single-id.sh` `install-shims` output, before merging changes to those files.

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
