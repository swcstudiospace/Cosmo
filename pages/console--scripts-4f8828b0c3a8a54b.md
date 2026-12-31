<!-- openwiki:v1 {"module":"console/scripts","sourcesHash":"73f8877e8e9bc37eb6ca449aed02f3866ccf21aa63cf37a70dc039c6ffe20bce","sourceSha":"ca225370a27dbd7644b567caccab5fe5a2667045","sources":["console/scripts/plane-smoke.ts","console/scripts/sync-to-space.mjs","console/scripts/vendor-registries.mjs","console/scripts/verify-deploy-anchor.mjs","console/scripts/verify-sdk-anchor.mjs","console/scripts/verify-vendor-sdk.mjs"]} -->
# console/scripts

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

Standalone operational scripts for smoke-testing the data plane, syncing the console tree to a Space, vendoring command registries, and verifying the vendored Space SDK against pins.

## Interface

- `console/scripts/plane-smoke.ts` exports nothing; it runs top-level, reads `DATABEND_HTTP_URL`, `DATABEND_USER`, and `DATABEND_PASSWORD`, imports `planeGetShellPrefs`, `planeSaveShellPrefs`, and `planePublish` from `../server/src/plane`, and loads `../drizzle-plane/0001_shell_prefs.sql`.
- `console/scripts/sync-to-space.mjs` takes exactly one positional target directory and an optional `--dry-run` flag, and prints a manifest of added, changed, identical, target-only, and excluded files.
- `console/scripts/vendor-registries.mjs` takes no arguments shown; it reads `registries/pins.json` under the console directory and dispatches each project's `method` through its `EXTRACTORS` map to `extractGitFrontmatterDir`, `extractVpsGitShowJson`, `extractConnectorListTools`, or `extractGhTree`.
- `console/scripts/verify-deploy-anchor.mjs` takes `[--pin <​base64-sha512>] <​target>` or `--pin=<​value>`, also reads `VERIFY_DEPLOY_ANCHOR_SHA512`, and accepts a Space tree directory or a direct `.tgz` path as the target.
- `console/scripts/verify-sdk-anchor.mjs` takes `<​tarball> [pinFile] [pendingPinFile]`.
- `console/scripts/verify-vendor-sdk.mjs` takes no arguments and uses fixed paths under the console directory: `vendor/space-sdk.tgz`, `vendor/space-sdk.sha512`, `vendor/space-sdk.contents.json`, and `bun.lock`.

## Contracts

- `console/scripts/plane-smoke.ts` splits the DDL on `;` after dropping `--` lines, POSTs each statement to `${url}/v1/query` with an 8-second timeout, and exits 1 if any statement fails, if the shell-prefs write or read does not report `plane: "live"` with `navWidth` 232, or if the publish does not report `plane: "live"`.
- `console/scripts/sync-to-space.mjs` exits 1 on unknown flags, wrong positional count, or a missing, symlinked, or non-directory target. Its `walk` throws `SyncRefusal` on any symlink, skips `node_modules`, `.bun-cache`, `.git`, `client/dist`, `client/dist-cvm`, `server/dist`, `*.tsbuildinfo*`, and `app.db*` names, and excludes paths matching its `SECRET_PATH` regex. It `lstat`-checks each destination before hashing, refuses symlink, directory, or non-regular destinations, lists target-only files without deleting them, prints the manifest before reporting a refusal, and in apply mode pre-flights all destinations and ancestors before copying.
- `console/scripts/vendor-registries.mjs` validates every `pin.key` against a single-segment pattern and containment under `registries/` before creating directories. Extractors require a 40-hex `pinnedCommit`, a safe `owner/repo` slug, or allowlisted remote paths; zero entries is an error. On failure it writes a `status: "gap"` manifest only when `expectGap` is set, otherwise keeps any previous manifest's index row or writes no row for that project, always writes `registries/index.json`, and exits 1 if any non-gap failure occurred.
- `console/scripts/verify-deploy-anchor.mjs` exits 1 via `fail` when the in-tree pin is unreadable or malformed, when an out-of-band pin disagrees with the in-tree pin, when either tarball's base64 sha512 differs from the expected pin, when the target resolves to its own console directory or to the repo tarball, or when a `file:` dependency resolves outside the target tree. It writes nothing.
- `console/scripts/verify-sdk-anchor.mjs` treats a missing pin file as `null`; if both pins are `null` it prints a bootstrap message and exits 0. It exits 0 on a match with either pin and exits 1 otherwise or on a malformed existing pin.
- `console/scripts/verify-vendor-sdk.mjs` fails unless the tarball's base64 sha512 equals `vendor/space-sdk.sha512`, `bun.lock` contains `sha512-<​pin>`, and every regular tar member's sha256 matches `vendor/space-sdk.contents.json` with no extra or missing files. It rejects base-256 size fields, non-regular members, and member paths that are absolute, contain `..`, or contain `\`.

## Connections

- `console/scripts/plane-smoke.ts` depends on `server/src/plane`, the Databend HTTP query endpoint, and the JetStream publish path reached through `planePublish`.
- `console/scripts/sync-to-space.mjs` depends only on Node built-ins: `node:crypto`, `node:fs`, `node:path`, and `node:url`.
- `console/scripts/vendor-registries.mjs` depends on `node:child_process` to run `git`, `gh`, `python3`, and `~/workspace/vps-ssh/vps-ssh.sh`, plus `node:fs`, `node:os`, `node:path`, and `node:url`.
- `console/scripts/verify-deploy-anchor.mjs` and `console/scripts/verify-sdk-anchor.mjs` depend on `node:crypto`, `node:fs`, and `node:path`; `console/scripts/verify-vendor-sdk.mjs` additionally uses `node:zlib` for in-process gunzip and tar parsing.

## Review notes

- Check argument parsing and exit paths in each script, since usage errors, refusals, and bootstrap passes are distinguished only by `process.exit` calls and console output.
- In `console/scripts/sync-to-space.mjs`, check changes to `SKIP_DIR_NAMES`, `SKIP_DIR_PATHS`, `SECRET_PATH`, and the pre-flight loop against the classification and copy loops that share the same relative paths.
- In `console/scripts/vendor-registries.mjs`, check any new extractor against `assertPinnedCommit`, `assertSourceRepo`, `assertRemotePin`, and `assertSafePinKey`, and check that failure handling still writes the index and preserves or omits rows as coded.
- In the three verify scripts, check pin-format regexes, path resolution and containment, hash encodings, and the tar parser's header offsets and type handling together, since a change in one affects the comparisons in the others.

<!-- openwiki:generated -->

## Files

- `console/scripts/plane-smoke.ts`
- `console/scripts/sync-to-space.mjs`
- `console/scripts/vendor-registries.mjs`
- `console/scripts/verify-deploy-anchor.mjs`
- `console/scripts/verify-sdk-anchor.mjs`
- `console/scripts/verify-vendor-sdk.mjs`
