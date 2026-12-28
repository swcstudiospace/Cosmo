<!-- openwiki:v1 {"module":".github","sourcesHash":"b6b22dc71ae92bb51639e51a5608060a6f1e7c50805fa629588282f16553bb85","sourceSha":"345961b1ec4c44c833b9463390ff035c2779c0fe","sources":[".github/ISSUE_TEMPLATE/bug_report.yml",".github/ISSUE_TEMPLATE/config.yml",".github/ISSUE_TEMPLATE/feature_request.yml",".github/actionlint.yaml",".github/dependabot.yml",".github/workflows/bazel.yml",".github/workflows/ci-podman-single-id.sh",".github/workflows/host-ci.yml",".github/workflows/kernel.yml",".github/workflows/muse-review.yml",".github/workflows/omp-sandbox.yml",".github/workflows/openwiki.yml",".github/workflows/session-provider-ci.yml"]} -->
# .github

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of the codebase defines the repository's GitHub issue forms, automation configuration, CI workflows, and a CI helper script.

## Interface

- `.github/ISSUE_TEMPLATE/bug_report.yml` and `.github/ISSUE_TEMPLATE/feature_request.yml` are invoked by GitHub when a user opens an issue; `.github/ISSUE_TEMPLATE/config.yml` disables blank issues and supplies two contact links. `.github/dependabot.yml` schedules weekly `github-actions` updates with `open-pull-requests-limit: 5`. `.github/actionlint.yaml` declares the `omega-ci` self-hosted runner label for actionlint.
- `.github/workflows/bazel.yml` (`Bazel`), `.github/workflows/host-ci.yml` (`host-ci`), and `.github/workflows/session-provider-ci.yml` (`session-provider-ci`) run on `push` to `main` and on `pull_request`; `.github/workflows/kernel.yml`, `.github/workflows/omp-sandbox.yml`, and `.github/workflows/session-provider-ci.yml` additionally filter by changed paths. `.github/workflows/muse-review.yml` (`Muse Review`) runs on `pull_request` (`opened`, `synchronize`, `reopened`) or `workflow_dispatch` with `pr_number`, `head_ref`, `head_sha`, and `head_author` inputs. `.github/workflows/openwiki.yml` (`OpenWiki`) runs on `push` to `main` or `workflow_dispatch` with `max_pages`.
- `.github/workflows/ci-podman-single-id.sh` is invoked as `setup`, `install-shims DEST`, or `install-engine DEST`; any other argument prints a usage line and exits `2`.

## Contracts

- Most jobs guard pull requests with `github.event.pull_request.head.repo.full_name == github.repository`; `.github/workflows/openwiki.yml`'s `build` job also requires `github.ref == 'refs/heads/main'`.
- `.github/workflows/bazel.yml` fails if `git ls-files` contains any `user.bazelrc` (case-insensitive), any `tools/bazel.rc`, or if committed `.bazelrc` files import a workspace rc file; it also fails when `MODULE.bazel.lock` is not tracked. It then runs `bazel build //... --config=ci` and `bazel test //... --config=ci`, and uploads `MODULE.bazel.lock` with `if: always()`.
- `.github/workflows/muse-review.yml` resolves `REVIEWER_REF` from the base branch's copy of itself via the GitHub API and exits `1` if the base SHA, base file, or a whole-token 40-hex pin cannot be obtained; a malformed local pin is reported as `invalid`, and a differing valid pin is emitted as the `drift` output. It exits `1` if caller model fallbacks extracted from `.github/workflows/muse-review.yml` do not match defaults extracted from the pinned driver's `src/review/api-providers.ts`.
- `.github/workflows/ci-podman-single-id.sh` under `set -eu` requires `RUNNER_TEMP`, `GITHUB_ENV`, and `GITHUB_PATH` for `setup`, writes `newuidmap`/`newgidmap` shims that emit a single `count=1` mapping (falling back to `0 $mine 1`), writes `docker`/`podman` shims that `exec /usr/bin/podman`, compiles `ci-fakechown.so` whose `chown` family returns `0`, chooses `overlay` with `/usr/bin/fuse-overlayfs` only when `/dev/fuse` and that binary exist, otherwise `vfs`, and exits `1` after `diagnose` if `podman info` fails.
- `.github/workflows/openwiki.yml` splits work into `build` (`contents: read`) and `publish` (`contents: write`, no checkout); `publish` runs only when `build` outputs `publishable=true`, which is set when the generator exits `0` or `1`, and `build` exits `1` without `MUSE_AUTH_JSON` or on Muse preflight failure.

## Connections

- Workflows read `vars.CI_RUNNER` or `vars.CI_REVIEW_RUNNER` with `ubuntu-latest`/`ubuntu-24.04` fallbacks, and pinned actions include `actions/checkout`, `actions/cache`, `actions/upload-artifact`, `actions/download-artifact`, `bazel-contrib/setup-bazel`, `erlef/setup-beam`, `oven-sh/setup-bun`, `actions/setup-python`, `actions/setup-node`, and `Swatinem/rust-cache`.
- `.github/workflows/muse-review.yml` and `.github/workflows/openwiki.yml` check out or clone `swcstudiospace/ultrathink` at pinned refs, download a Muse binary whose manifest SHA-256 must equal `MUSE_SHA256` (`57732db89e25a58196c923b3790aa3e2a85b8d1ad5094492384792260e65b538`), and consume secrets including `MUSE_AUTH_JSON`, `MUSE_OAUTH_TOKEN`, `MUSE_BOT_APP_ID`, `MUSE_BOT_PRIVATE_KEY`, `ANTHROPIC_API_KEY`, `DEEPSEEK_API_KEY`, `OPENROUTER_API_KEY`, `SUBSTRATE_URL`, `SUBSTRATE_TOKEN`, `MUSE_PANEL_SECRET`, and `QWEN_AUTH_JSON`.
- `.github/workflows/kernel.yml` downloads Bazelisk `1.31.0` verified against `BAZELISK_SHA256`, then runs scripts under `kernel/toolchain/` and conformance via `kernel/conformance/run.exs` against both Rattle and Rust port binaries.

## Review notes

- Check any change to `permissions`, the fork-pull-request `if:` guards, `concurrency` (`cancel-in-progress` differs by workflow), and `persist-credentials: false` where present.
- When bumping `REVIEWER_REF` or `MUSE_VERSION`/`MUSE_SHA256`, check the paired pins in both `.github/workflows/muse-review.yml` and `.github/workflows/openwiki.yml`, and that the model-fallback strings in `.github/workflows/muse-review.yml` still match the newly pinned driver.
- In `.github/workflows/ci-podman-single-id.sh`, check changes to the ID-mapping selection, the `chown` stubs, storage driver selection, and `GITHUB_PATH`/`GITHUB_ENV` writes; note the usage text names only `setup` and `install-shims` while the `case` also accepts `install-engine`.
- In `.github/workflows/openwiki.yml`, check that `publish` still receives only the artifact (`index.md`, `pages/*.md`) and that `publishable` gating on generator exit codes `0`/`1` is preserved.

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
