<!-- openwiki:v1 {"module":"cosmo_host","sourcesHash":"14d1224801a127361a2f8f63f67f360cfedc76c345a295c3165b3dbd01d6e27e","sourceSha":"b15de9f8a0361acc7274dbfd8914c74a6af1df76","sources":["cosmo_host/deploy/agentos.sh","cosmo_host/deploy/cosmo-host-health.sh","cosmo_host/deploy/distro/build.sh","cosmo_host/deploy/distro/manifest.py","cosmo_host/deploy/guests/install.sh","cosmo_host/deploy/release.sh"]} -->
# cosmo_host

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This module is the host-side deployment tooling that installs pinned components, builds and judges the guest distro, provisions guests, releases the host, and restarts it on repeated health failures.

## Interface

- `cosmo_host/deploy/agentos.sh`: runnable with no arguments; reads `COSMO_AGENTOS_ROOT` and `COSMO_HOST_ENV` and rewrites `COSMO_AGENTOS_SHARED`, `COSMO_AGENTOS_SIDECAR`, and `COSMO_AGENTOS_SOFTWARE` in that env file.
- `cosmo_host/deploy/cosmo-host-health.sh`: runnable probe; reads `HEALTH_URL`, `HEALTH_FAILS`, `STATE_DIRECTORY`, and `RESTART_CMD`.
- `cosmo_host/deploy/distro/build.sh`: runnable pipeline; reads `OUT`, `BUILD_DIR`, `MKOSI`, `LOAD_MAX`, and `ALLOW_HIGH_LOAD`; calls `cosmo_host/deploy/distro/manifest.py` as `render` then `measure`.
- `cosmo_host/deploy/distro/manifest.py`: CLI with `render <​definition> <​build_dir>`, `measure <​root> <​out> [--name NAME]`, and `judge --port BINARY --definition FILE --measured FILE`.
- `cosmo_host/deploy/guests/install.sh`: runnable as root; accepts `--user NAME` or `--uninstall`, defaulting the owner from `SUDO_USER`.
- `cosmo_host/deploy/release.sh`: runnable as `release.sh [ref]`; reads `COSMO_HOST_ROOT`, `COSMO_HOST_SOURCE`, and `HEALTH_URL`.

## Contracts

- `cosmo_host/deploy/agentos.sh` exits unless `uname -m` is `x86_64`; keeps an existing sidecar or coreutils file only if its SHA-256 matches the pinned digest, otherwise downloads over HTTPS to a `.part` file, deletes it and exits on a digest mismatch, and only then moves it into place.
- `cosmo_host/deploy/cosmo-host-health.sh` treats a probe as success only when the body contains both `"status":"ok"` and `"native":"loaded"`; it persists the consecutive-failure count, clears it on success and at the limit, and runs `try-restart` only when the count reaches `HEALTH_FAILS` (default 3).
- `cosmo_host/deploy/distro/manifest.py` `validate_definition` enforces token, text, absolute-path, user-name, service-name, and optional `executor_sha256` hex shapes, rejecting `..` or `/` in service names; `render` deletes the build directory only after its real path is under `/data/administrator/scratch/` or `/tmp/` and is not a symlink.
- `cosmo_host/deploy/distro/manifest.py` `measure` records only regular non-symlink files with `path`, `bytes`, and `sha256`, sorted by UTF-8 path; `judge` rejects frames over `MAX_FRAME`, requires `verified` verdicts with 64-hex digests, and fails on any chunk or seal mismatch.
- `cosmo_host/deploy/distro/build.sh` refuses to build when the 1-minute load average is at least `LOAD_MAX` (default 40) unless `ALLOW_HIGH_LOAD=1`, requires an executable mkosi, and refuses an image-sourced executor whose SHA-256 differs from `definition.json`'s `executor_sha256` when that pin is non-empty.
- `cosmo_host/deploy/guests/install.sh` exits unless run as root with `docker`, `nomad`, `curl`, `python3`, and `openssl` present, Wanda's Nomad files present, `wanda-nomad` active, and both Kata runtimes reported by Docker; its install path writes the env file at mode `0400`, owned by the named non-root user.
- `cosmo_host/deploy/release.sh` resolves the given ref to a commit, builds that checkout, points `current` at it, restarts `cosmo-host`, and polls health for up to 90 attempts; on restart or health failure it repoints `current` to the previous release and restarts again when a distinct previous release exists.

## Connections

- `cosmo_host/deploy/agentos.sh` depends on `curl`, `sha256sum`, and the release base URL it constructs from its pinned version.
- `cosmo_host/deploy/distro/build.sh` depends on `docker`, `cargo`, `python3`, the `cosmo-guest` image or the `cosmo_executor` crate, and the mkosi binary it resolves.
- `cosmo_host/deploy/distro/manifest.py` `judge` depends on an external port binary speaking 4-byte big-endian length-prefixed JSON over stdio.
- `cosmo_host/deploy/guests/install.sh` depends on the Nomad HTTPS API at `127.0.0.1:4646`, Wanda's CA and management token under `/etc/wanda`, Docker, and `nomad alloc exec` for its per-kernel checks.
- `cosmo_host/deploy/release.sh` depends on `git`, `mix`, `cargo`, `curl`, `sudo`, and `systemctl`.

## Review notes

- Check version and both SHA-256 pins in `cosmo_host/deploy/agentos.sh` move together, and that the env-file rewrite still preserves unrelated lines and the file's existing mode.
- Check the two literal health substrings stay identical across `cosmo_host/deploy/cosmo-host-health.sh` and `cosmo_host/deploy/release.sh`, since both gate restart and rollback on exact greps.
- Check the executor pin path in `cosmo_host/deploy/distro/build.sh`: the cargo fallback build is exempt from `pin_ok`, so any change there alters what the measured manifest can bind.
- Check `BUILD_DIR_ROOTS` and the definition field validators in `cosmo_host/deploy/distro/manifest.py` before adding new definition fields, since unvalidated fields would be interpolated into generated files.
- Check token and key handling in `cosmo_host/deploy/guests/install.sh`: the management token is passed to `curl` via a header file descriptor, and the client key and env file modes are set explicitly.
- Check the rollback guard in `cosmo_host/deploy/release.sh` for the first-release case, where there is no previous target to restore.

<!-- openwiki:generated -->

## Files

- `cosmo_host/deploy/agentos.sh`
- `cosmo_host/deploy/cosmo-host-health.sh`
- `cosmo_host/deploy/distro/build.sh`
- `cosmo_host/deploy/distro/manifest.py`
- `cosmo_host/deploy/guests/install.sh`
- `cosmo_host/deploy/release.sh`
