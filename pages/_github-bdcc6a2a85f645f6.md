<!-- openwiki:v1 {"module":".github","sourcesHash":"d9e2ee0d50248870c25761bfc50ea8955767554c660e7eee3d4844f792750016","sourceSha":"6f53eb79a8cce02de0bdfc2223a67254b7de3bfb","sources":[".github/ISSUE_TEMPLATE/bug_report.yml",".github/ISSUE_TEMPLATE/config.yml",".github/ISSUE_TEMPLATE/feature_request.yml",".github/actionlint.yaml",".github/dependabot.yml",".github/workflows/bazel.yml",".github/workflows/ci-podman-single-id.sh",".github/workflows/duet-connector-ci.yml",".github/workflows/host-ci.yml",".github/workflows/kernel.yml",".github/workflows/muse-review.yml",".github/workflows/openwiki.yml",".github/workflows/session-provider-ci.yml"]} -->
# .github

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of the codebase configures GitHub issue intake and the continuous-integration, review, and wiki workflows for the repository.

## Interface

- `.github/ISSUE_TEMPLATE/bug_report.yml`, `.github/ISSUE_TEMPLATE/feature_request.yml`, and `.github/ISSUE_TEMPLATE/config.yml` are invoked by GitHub issue creation; `config.yml` sets `blank_issues_enabled: false` and defines documentation and security-report contact links.
- `.github/workflows/bazel.yml` exposes the `Bazel` workflow on pull requests, pushes to `main`, and `workflow_dispatch`.
- `.github/workflows/duet-connector-ci.yml` runs on pushes and pull requests touching `duet-connector/**` or the workflow file itself.
- `.github/workflows/host-ci.yml` runs on pushes to `main` and on pull requests without path filters.
- `.github/workflows/kernel.yml` runs on pushes and pull requests touching `kernel/**`, `cosmo_host/native/cosmo_kernel/**`, or the workflow file.
- `.github/workflows/muse-review.yml` runs on `opened`, `synchronize`, and `reopened` pull requests, and on `workflow_dispatch` with `pr_number`, `head_ref`, `head_sha`, and `head_author` inputs.
- `.github/workflows/openwiki.yml` runs on pushes to `main` and on `workflow_dispatch` with a `max_pages` input defaulting to `"30"`.
- `.github/workflows/session-provider-ci.yml` runs on pushes and pull requests touching `session-provider/**` or the workflow file.
- `.github/workflows/ci-podman-single-id.sh` dispatches on its first argument: `setup`, `install-shims DEST`, and `install-engine DEST`; other arguments exit 2 after printing usage naming only `setup` and `install-shims`.
- `.github/dependabot.yml` defines one weekly `github-actions` update entry for directory `/` with `open-pull-requests-limit: 5`, and `.github/actionlint.yaml` declares the `omega-ci` self-hosted runner label.

## Contracts

- Most jobs repeat the guard `github.event_name != 'pull_request' || github.event.pull_request.head.repo.full_name == github.repository`; `.github/workflows/kernel.yml`, `.github/workflows/bazel.yml`, `.github/workflows/host-ci.yml`, `.github/workflows/duet-connector-ci.yml`, `.github/workflows/muse-review.yml`, and `.github/workflows/session-provider-ci.yml` each carry a form of it.
- `.github/workflows/bazel.yml` fails the job if `git ls-files` finds any `user.bazelrc` in any case, if a committed rc file imports `user.bazelrc`, if `.bazelrc` contains any import line, or if `tools/bazel.rc` is committed; it also fails if `MODULE.bazel.lock` is not tracked, before running `bazel build //... --config=ci` and `bazel test //... --config=ci`.
- `.github/workflows/muse-review.yml` reads the grading `REVIEWER_REF` from the base branch's copy of the workflow fetched at the base SHA, requires the extracted token to match `^[0-9a-f]{40}$`, and exits 1 with no fallback to the local pin on any resolution failure; it sanitises the local pin to `invalid` unless it is 40 hex, compares caller model fallbacks against `src/review/api-providers.ts` in the reviewer checkout and exits 1 on extraction failure or mismatch, and its Muse binary step exits 1 if the manifest has no Linux x86 artifact or its SHA-256 differs from `MUSE_SHA256`.
- `.github/workflows/openwiki.yml` restricts its `build` job to `github.ref == 'refs/heads/main'`, sets the `publishable` output only when the generator exit status is 0 or 1, and gates artifact upload and the `publish` job on that output; `publish` declares `contents: write` and contains no checkout step.
- `.github/workflows/ci-podman-single-id.sh` runs under `set -eu`, requires `RUNNER_TEMP`, `GITHUB_ENV`, and `GITHUB_PATH` in `setup`, writes `newuidmap`/`newgidmap` shims that select a count-1 mapping matching the caller's own id or fall back to `0 <​id> 1`, and exits 1 after `diagnose` if `podman info` fails.
- Both issue templates mark most fields `required: true`; the bug template additionally requires the secrets-check checkbox, while the feature template leaves its verification field optional.

## Connections

- Jobs resolve runners through `vars.CI_RUNNER`, `vars.CI_REVIEW_RUNNER`, or literal labels including `ubuntu-latest` and `ubuntu-24.04`.
- Workflows consume pinned third-party actions including `actions/checkout`, `bazel-contrib/setup-bazel`, `actions/setup-node`, `erlef/setup-beam`, `actions/cache`, `actions/upload-artifact`, `actions/download-artifact`, `oven-sh/setup-bun`, and `actions/setup-python`.
- `.github/workflows/muse-review.yml` and `.github/workflows/openwiki.yml` both check out or clone `swcstudiospace/ultrathink`, download a Muse binary from `lookaside.facebook.com`, and read secrets including `MUSE_AUTH_JSON`; `muse-review.yml` additionally reads bot, model-provider, and substrate secrets in its final step.
- `.github/workflows/kernel.yml` downloads Bazelisk 1.31.0 from `github.com/bazelbuild/bazelisk` and verifies it against a hard-coded SHA-256 before use.

## Review notes

- Check that any change to a trigger's `paths` still covers both the target tree and the workflow file itself where the current files do so.
- Check pinned action SHAs, `REVIEWER_REF`, Bazelisk and Muse version/hash pins, and the reviewer model fallback strings together, since `.github/workflows/muse-review.yml` fails closed when they drift from the reviewer source it checks out.
- Check top-level versus job-level `permissions` blocks, especially in `.github/workflows/muse-review.yml` and `.github/workflows/openwiki.yml`, where write grants are job-scoped.
- Check that edits to `.github/workflows/ci-podman-single-id.sh` keep the `setup` output variables (`XDG_RUNTIME_DIR`, `CONTAINERS_STORAGE_CONF`, `CONTAINERS_CONF`, `BUILDAH_ISOLATION`, `OMEGA_CI_FAKECHOWN`) and the `GITHUB_PATH` prepend intact, since later steps consume them by name.
- Check concurrency groups and `cancel-in-progress` values per workflow, as they differ: `muse-review.yml`, `host-ci.yml`, `duet-connector-ci.yml`, and `openwiki.yml` set `false`, while `bazel.yml` and `kernel.yml` set `true`.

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
