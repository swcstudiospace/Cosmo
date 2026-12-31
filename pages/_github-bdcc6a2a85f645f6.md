<!-- openwiki:v1 {"module":".github","sourcesHash":"7fdce2523d252012ec5fe0929e6f62b3e9b7236111cb6eeae930bef58431c75f","sourceSha":"d6aa3a1a6f326e665346b74166a2aa0b5ebcab4a","sources":[".github/ISSUE_TEMPLATE/bug_report.yml",".github/ISSUE_TEMPLATE/config.yml",".github/ISSUE_TEMPLATE/feature_request.yml",".github/actionlint.yaml",".github/dependabot.yml",".github/workflows/bazel.yml",".github/workflows/ci-podman-single-id.sh",".github/workflows/console-ci.yml",".github/workflows/console-sdk-anchor.yml",".github/workflows/duet-connector-ci.yml",".github/workflows/host-ci.yml",".github/workflows/kernel.yml",".github/workflows/muse-review.yml",".github/workflows/openwiki.yml",".github/workflows/session-provider-ci.yml"]} -->
# .github

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This directory configures GitHub issue intake, dependency updates, lint validation, and CI, review, and wiki automation for the repository.

## Interface

- Issue forms: `.github/ISSUE_TEMPLATE/bug_report.yml` applies label `bug` and requires `what`, `repro`, `expected`, `version`, and a `secrets` checkbox option; `.github/ISSUE_TEMPLATE/feature_request.yml` applies label `enhancement` and requires `user` and `scope`, with optional `verify`.
- `.github/ISSUE_TEMPLATE/config.yml` sets `blank_issues_enabled: false` and defines `Documentation` and `Security reports` contact links.
- Workflows triggered by `pull_request`, `push` to `main`, and/or `workflow_dispatch`: `.github/workflows/bazel.yml`, `.github/workflows/console-ci.yml`, `.github/workflows/console-sdk-anchor.yml`, `.github/workflows/duet-connector-ci.yml`, `.github/workflows/host-ci.yml`, `.github/workflows/kernel.yml`, `.github/workflows/muse-review.yml`, `.github/workflows/openwiki.yml`, and `.github/workflows/session-provider-ci.yml`. Several are path-filtered to their subsystem and workflow file.
- `.github/workflows/ci-podman-single-id.sh` dispatches on its first argument: `setup`, `install-shims DEST`, and `install-engine DEST`; other or missing arguments print usage to stderr and exit 2.
- `.github/dependabot.yml` declares one `github-actions` update entry for directory `/`; `.github/actionlint.yaml` declares the self-hosted runner label `omega-ci`.

## Contracts

- Most workflows set top-level `permissions: contents: read`. Exceptions in the shown files are `.github/workflows/muse-review.yml`, whose job adds `contents: write`, `checks: write`, and `pull-requests: write`, and `.github/workflows/openwiki.yml`, whose `publish` job sets `contents: write` while `build` remains read-only.
- Multiple jobs skip pull requests whose head repository differs from the base repository through a job- or workflow-level `if` comparing `github.event.pull_request.head.repo.full_name` to `github.repository`.
- `.github/workflows/bazel.yml` exits 1 if `git ls-files` finds any `user.bazelrc` basename or `tools/bazel.rc`, if committed rc files contain matching `import` lines for `user.bazelrc`, or if `.bazelrc` contains any `import` line; it also exits 1 if `MODULE.bazel.lock` is not tracked, then runs `bazel build //... --config=ci` and `bazel test //... --config=ci`.
- `.github/workflows/console-sdk-anchor.yml` runs on `pull_request_target`, checks out the base branch into `base` and only `console/vendor` from the PR head into `pr`, and runs `node base/console/scripts/verify-sdk-anchor.mjs` against paths under `pr/` and `base/`.
- `.github/workflows/muse-review.yml` resolves a reviewer pin by fetching the base branch `.github/workflows/muse-review.yml` through `gh api`, requiring a whole-token match to `^[0-9a-f]{40}$`, and exits 1 on unresolved PR coordinates, missing base SHA, fetch failure, or invalid pin; it checks out the reviewer repository at that resolved ref and compares extracted model fallback strings, exiting 1 on extraction failure or mismatch.
- `.github/workflows/openwiki.yml` gates `build` on `github.ref == 'refs/heads/main'`, sets output `publishable` only when its wiki CLI exit status is 0 or 1, and gates artifact upload and `publish` on that output.

## Connections

- Workflows consume repository variables such as `CI_RUNNER`, `CI_REVIEW_RUNNER`, `ULTRATHINK_CLAUDE_REVIEW_MODEL`, `ULTRATHINK_DEEPSEEK_REVIEW_MODEL`, and `ULTRATHINK_OPENROUTER_MODEL`, and named secrets including `MUSE_OAUTH_TOKEN`, `MUSE_AUTH_JSON`, `QWEN_AUTH_JSON`, `MUSE_BOT_APP_ID`, `MUSE_BOT_PRIVATE_KEY`, `ANTHROPIC_API_KEY`, `DEEPSEEK_API_KEY`, `OPENROUTER_API_KEY`, `SUBSTRATE_URL`, `SUBSTRATE_TOKEN`, and `MUSE_PANEL_SECRET`.
- Pinned external actions include `actions/checkout`, `actions/cache`, `actions/upload-artifact`, `actions/download-artifact`, `bazel-contrib/setup-bazel`, `oven-sh/setup-bun`, `actions/setup-node`, `actions/setup-python`, and `erlef/setup-beam`, several pinned by full commit SHA in the shown files.
- `.github/workflows/muse-review.yml` and `.github/workflows/openwiki.yml` fetch external code or binaries from `swcstudiospace/ultrathink`, a Muse manifest/download URL, `omp.sh`, and npm; `.github/workflows/kernel.yml` downloads Bazelisk from a GitHub release URL and verifies it against a SHA-256 value in the file.
- `.github/workflows/ci-podman-single-id.sh` writes `newuidmap`, `newgidmap`, `docker`, and `podman` shims, compiles a shared object with `gcc`, and appends paths and variables to `GITHUB_PATH` and `GITHUB_ENV`.

## Review notes

- Check any permission widening, removal of the same-repository pull-request guard, changed `persist-credentials` setting, or new step that executes code from a PR checkout, especially in `.github/workflows/console-sdk-anchor.yml`, `.github/workflows/muse-review.yml`, and `.github/workflows/openwiki.yml`.
- Check trigger and `paths` changes keep each workflow scoped to the files it lists, and that concurrency, timeout, and runner expressions remain consistent with neighbouring workflows.
- When pins change, verify paired values are updated together where the files pair them: Bazelisk version and SHA-256 in `.github/workflows/kernel.yml`, and Muse version and SHA-256 in `.github/workflows/muse-review.yml` and `.github/workflows/openwiki.yml`.
- For `.github/workflows/ci-podman-single-id.sh`, exercise each dispatch branch including the exit-2 default, and verify generated shim contents, file modes `0755`, and `GITHUB_ENV`/`GITHUB_PATH` writes.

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
