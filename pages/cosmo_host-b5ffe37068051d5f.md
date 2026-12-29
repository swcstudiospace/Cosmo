<!-- openwiki:v1 {"module":"cosmo_host","sourcesHash":"ab21969e3fbe2889b634fc464f05a702f027edcee0d2206855fd3d91f8e7e2e8","sourceSha":"2b3e010d93953ecfacfed1411cba5d802db64a8b","sources":["cosmo_host/deploy/cosmo-host-health.sh","cosmo_host/deploy/distro/build.sh","cosmo_host/deploy/distro/manifest.py","cosmo_host/deploy/guests/install.sh","cosmo_host/deploy/release.sh"]} -->
# cosmo_host

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of the codebase is the deployment tooling for building, releasing, health-checking, and provisioning guests for the `cosmo_host` service.

## Interface

`cosmo_host/deploy/cosmo-host-health.sh` takes no arguments and is configured by `HEALTH_URL` (default `[link removed]`), `HEALTH_FAILS` (default `3`), `STATE_DIRECTORY`, and `RESTART_CMD` (default `systemctl try-restart cosmo-host.service`).

`cosmo_host/deploy/release.sh` takes an optional git ref argument (default `main`) and is configured by `COSMO_HOST_ROOT`, `COSMO_HOST_REPO`, and `HEALTH_URL`.

`cosmo_host/deploy/distro/build.sh` takes no arguments and is configured by `OUT`, `BUILD_DIR`, `MKOSI`, `LOAD_MAX` (default `40`), and `ALLOW_HIGH_LOAD`; it invokes `cosmo_host/deploy/distro/manifest.py` in `render` and `measure` modes.

`cosmo_host/deploy/distro/manifest.py` exposes CLI subcommands `render <​definition> <​build_dir>`, `measure <​root> <​out> [--name NAME]`, and `judge --port BINARY --definition PATH --measured PATH`, returning exit `0` on success, `1` on judge failure, and `2` otherwise.

`cosmo_host/deploy/guests/install.sh` accepts `--user NAME` or `--uninstall`, uses `SUDO_USER` as the default owner, and writes `COSMO_NOMAD_ADDR`, `COSMO_NOMAD_TOKEN`, `COSMO_NOMAD_CACERT`, `COSMO_NOMAD_CLIENT_CERT`, and `COSMO_NOMAD_CLIENT_KEY` to its generated env file.

## Contracts

`cosmo_host/deploy/cosmo-host-health.sh` treats a probe as successful only when `curl -fsS -m 10` succeeds and the body contains both `"status":"ok"` and `"native":"loaded"`; it deletes the failure-count file on success, increments and persists the count on failure, and only runs `RESTART_CMD` when the count reaches the limit, clearing the count first.

`cosmo_host/deploy/release.sh` resolves the ref to a SHA via `gh api`, clones or reuses `releases/<​sha[0:12]>` under the root, checks out that SHA detached, builds the Elixir project and the `cosmo_turn_port`, `cosmo_verify_port`, `cosmo_distro_port`, and `cosmo_agentos_port` binaries, points `current` at the new directory, restarts `cosmo-host`, and requires the same two health strings within 90 attempts at 2-second intervals; on restart or health failure it repoints `current` to the previous release, restarts again, and rechecks health.

`cosmo_host/deploy/distro/build.sh` canonicalises `OUT` and `BUILD_DIR` to absolute paths before changing directory, exits `1` if no executable `mkosi` is found, and exits `1` if the 1-minute load average is at least `LOAD_MAX` unless `ALLOW_HIGH_LOAD=1`. It reuses `definition/files/usr/local/bin/cosmo-executor` only if the file is non-empty, starts with ELF magic `7f454c46`, and matches the `executor_sha256` pin from `definition.json` when that pin is non-empty; otherwise it sources the binary from a `cosmo-guest` Docker image (pin-checked) or from a cargo musl build of `native/cosmo_executor` (not pin-checked), rejects a sourced binary failing the ELF/non-empty check, exits `1` if the `mkosi` output tree is missing, and copies `mkosi.extra/` verbatim into the tree when `usr/local/bin/cosmo-executor` is absent there.

`cosmo_host/deploy/distro/manifest.py` validates definitions before rendering: `name`, `base`, `release`, `architecture`, `kernel`, and each package must match `^[A-Za-z0-9][A-Za-z0-9.+_:-]*$`, `entry` and user `home`/`shell` must be absolute whitespace-free paths, user names must match `^[a-z_][a-z0-9_-]*$`, service names must match `^[A-Za-z0-9_@​.+:-]+$` with no `..` or `/`, and `executor_sha256` if present must be 64 lowercase hex characters. `render` rejects a build directory that is a symlink or whose real path is outside `/data/administrator/scratch/` or `/tmp/`, deletes and recreates it, and generates `mkosi.conf`, `usr/lib/sysusers.d/cosmo-distro.conf`, and `multi-user.target.wants` symlinks. `measure` records only non-symlink regular files as `{"path", "bytes", "sha256"}` entries sorted by UTF-8 path bytes. `judge` rejects frames over `4194304` bytes, requires each `CHUNK` and `SEAL` reply to have verdict `verified` and a 64-hex `sha256`, derives definition-chunk digests by admitting each definition chunk against the measured chunk at the same position, derives measured digests by chunking each measured chunk against itself, and seals the two lists.

`cosmo_host/deploy/guests/install.sh` exits non-zero unless run as root, the required tools and Wanda TLS/token files exist, `wanda-nomad` is active, the owner is an existing non-root user, and Docker reports both `kata-linux` and `kata-asterinas` runtimes. It recreates the client certificate when missing, expiring within 90 days, or failing `openssl verify`, replaces a stored Nomad token that no longer authenticates, and on `--uninstall` purges jobs, deletes tokens, policy, and namespace with retries, and removes the image and `/etc/cosmo-guest`.

## Connections

The scripts depend on `curl`, `systemctl`, `python3`, `docker`, `cargo`, `gh`, `git`, `mix`, `nomad`, and `openssl`. `cosmo_host/deploy/guests/install.sh` reads `/etc/wanda/tls/` material and the `wanda-nomad` service, writes `/etc/cosmo-guest/`, and dispatches the `cosmo-guest` Nomad job for kernels `linux` and `asterinas`. `cosmo_host/deploy/distro/manifest.py` talks to a distro port binary over stdio using 4-byte big-endian length-prefixed JSON. `cosmo_host/deploy/release.sh` and `cosmo_host/deploy/cosmo-host-health.sh` both probe `[link removed]` by default.

## Review notes

Check changes to the health-string matching, failure-count file handling, and `try-restart` invocation in `cosmo_host/deploy/cosmo-host-health.sh`, and the rollback condition (`previous` set and different from the new directory) in `cosmo_host/deploy/release.sh`. Check the build-directory allowlist, the recursive delete in `render`, definition field validators, and frame-size and digest checks in `cosmo_host/deploy/distro/manifest.py`. Check pin enforcement paths, especially the unpinned cargo fallback, and the load-average gate in `cosmo_host/deploy/distro/build.sh`. Check root/owner/TLS/token file permissions, namespace-scoped Nomad calls, and the per-kernel guest probes (loopback-only interfaces, unwritable root, executor `--sole --wipe` and `--sole --end`, terminal allocation state) in `cosmo_host/deploy/guests/install.sh`.

<!-- openwiki:generated -->

## Files

- `cosmo_host/deploy/cosmo-host-health.sh`
- `cosmo_host/deploy/distro/build.sh`
- `cosmo_host/deploy/distro/manifest.py`
- `cosmo_host/deploy/guests/install.sh`
- `cosmo_host/deploy/release.sh`
