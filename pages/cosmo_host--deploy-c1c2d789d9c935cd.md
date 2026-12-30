<!-- openwiki:v1 {"module":"cosmo_host/deploy","sourcesHash":"2ebaa43c5edd8c3f28b4c98cafea30bcaeb65b487fd06a454ae6b5f97e7812ea","sourceSha":"1b0e5c468fef95d0c5cc7edf0c0c96dc30ed26b3","sources":["cosmo_host/deploy/agentos.sh","cosmo_host/deploy/cosmo-host-alert.sh","cosmo_host/deploy/cosmo-host-health.sh","cosmo_host/deploy/distro/build.sh","cosmo_host/deploy/distro/manifest.py","cosmo_host/deploy/guests/install.sh","cosmo_host/deploy/release.sh","cosmo_host/deploy/rivet.sh"]} -->
# cosmo_host/deploy

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of the codebase provides shell and Python scripts to provision, build, release, monitor, and remove Cosmo host components on a Linux host.

## Interface

- `cosmo_host/deploy/agentos.sh` takes no arguments, reads `COSMO_AGENTOS_ROOT` and `COSMO_HOST_ENV`, downloads the pinned sidecar and coreutils files, and rewrites `COSMO_AGENTOS_SHARED`, `COSMO_AGENTOS_SIDECAR`, and `COSMO_AGENTOS_SOFTWARE` in the host env file.
- `cosmo_host/deploy/rivet.sh` takes no arguments, reads `COSMO_RIVET_ROOT`, `COSMO_HOST_ENV`, and `COSMO_RIVET_PORT`, installs the pinned engine under its root, writes `config.json` and `rivet.env` there, and rewrites `COSMO_RIVET_ENDPOINT` and `COSMO_RIVET_TOKEN` in the host env file.
- `cosmo_host/deploy/release.sh` takes an optional git ref argument, reads `COSMO_HOST_ROOT`, `COSMO_HOST_SOURCE`, `HEALTH_URL`, and `COSMO_HOST_ENV`, clones committed history into a per-commit release directory, builds it, repoints `current`, and restarts `cosmo-host` via `sudo systemctl`.
- `cosmo_host/deploy/cosmo-host-health.sh` takes no arguments, reads `HEALTH_URL`, `HEALTH_FAILS`, `STATE_DIRECTORY`, and `RESTART_CMD`, probes `/health` and `/ready`, and restarts `cosmo-host` after consecutive failures.
- `cosmo_host/deploy/cosmo-host-alert.sh` requires one `UNIT` argument, reads `COSMO_ALERT_WEBHOOK_URL`, and posts a JSON body containing unit, hostname, and UTC time to that URL.
- `cosmo_host/deploy/guests/install.sh` accepts `--user NAME` or `--uninstall`, requires EUID 0, builds a guest image, applies a Nomad namespace, policy, and job, writes `/etc/cosmo-guest/guests.env`, and dispatches one guest per kernel for verification; `--uninstall` purges jobs, tokens, policy, namespace, image, and `/etc/cosmo-guest`.
- `cosmo_host/deploy/distro/build.sh` takes no arguments, reads `OUT`, `BUILD_DIR`, `MKOSI`, `LOAD_MAX`, and `ALLOW_HIGH_LOAD`, sources or builds `cosmo-executor`, then invokes render, mkosi build, and measure.
- `cosmo_host/deploy/distro/manifest.py` provides `render`, `measure`, and `judge` subcommands; `judge` requires `--port`, `--definition`, and `--measured` and returns 0 only when its final verdict succeeds.

## Contracts

- `cosmo_host/deploy/agentos.sh` and `cosmo_host/deploy/rivet.sh` exit 1 when `uname -m` is not `x86_64`; both verify downloaded bytes against a hardcoded SHA-256 and delete the `.part` file and exit 1 on mismatch.
- `cosmo_host/deploy/agentos.sh` reuses an existing destination file whose digest already matches; `cosmo_host/deploy/rivet.sh` re-downloads only when its existing engine file does not match.
- `cosmo_host/deploy/agentos.sh`, `cosmo_host/deploy/rivet.sh`, and `cosmo_host/deploy/release.sh` rewrite env files by filtering out only the keys they own; `cosmo_host/deploy/rivet.sh` reuses an existing `RIVET_TOKEN` value from `rivet.env` when present and generates one otherwise.
- `cosmo_host/deploy/release.sh` resolves the requested ref to a commit before cloning, creates `SECRET_KEY_BASE` in the env file only when no line starting `SECRET_KEY_BASE=[redacted] is present, and on restart or health failure repoints `current` to the previous release and restarts again when a distinct previous release exists.
- `cosmo_host/deploy/cosmo-host-health.sh` counts consecutive probe failures in a state file, removes that file on success or after acting, uses `reset-failed` plus `start` for a failed unit, and otherwise uses `try-restart`.
- `cosmo_host/deploy/cosmo-host-alert.sh` exits 0 without posting when `COSMO_ALERT_WEBHOOK_URL` is empty or unset.
- `cosmo_host/deploy/distro/manifest.py` rejects definitions failing its token, text, absolute-path, user-name, service-name, and optional `executor_sha256` checks, and refuses a render build directory that is a symlink or whose real path is outside `/data/administrator/scratch/` or `/tmp/`; `render` deletes an existing build directory tree before recreating it.
- `cosmo_host/deploy/distro/manifest.py` measurement includes only non-symlink regular files, sorted by path bytes; its port protocol rejects oversized request frames and reply lengths outside `1..4194304`.
- `cosmo_host/deploy/distro/build.sh` refuses to start when the 1-minute load average is at least `LOAD_MAX` unless `ALLOW_HIGH_LOAD=1`, and refuses a pre-existing or docker-sourced `cosmo-executor` that is empty, non-ELF, or, for the docker path, mismatched to `executor_sha256` in `definition/definition.json`.
- `cosmo_host/deploy/guests/install.sh` exits 1 when required tools, Wanda files under `/etc/wanda`, active `wanda-nomad`, a non-root owner, or both Kata runtimes are absent.

## Connections

- `cosmo_host/deploy/agentos.sh` and `cosmo_host/deploy/rivet.sh` depend on `curl`, `sha256sum`, HTTPS access to `releases.rivet.dev`, and writable roots and env files.
- `cosmo_host/deploy/release.sh` depends on `git`, `/data/dev/env.sh`, `mix`, `cargo`, `curl`, `systemctl`, and `sudo`.
- `cosmo_host/deploy/cosmo-host-health.sh` and `cosmo_host/deploy/cosmo-host-alert.sh` depend on `curl` and, for health, `systemctl` and a writable state directory.
- `cosmo_host/deploy/distro/build.sh` depends on `python3`, a `mkosi` binary, `/proc/loadavg`, and optionally `docker` or the Cargo musl target for `cosmo_host/native/cosmo_executor`; `cosmo_host/deploy/distro/manifest.py` depends only on the Python standard library and, for `judge`, an external port binary speaking its framed stdio protocol.
- `cosmo_host/deploy/guests/install.sh` depends on `docker`, `nomad`, `curl`, `python3`, `openssl`, `systemctl`, files under `/etc/wanda`, and `cosmo_host/deploy/guests/Dockerfile`, `host-policy.hcl`, and `cosmo-guest.nomad.hcl` referenced by relative path.

## Review notes

- Check that version strings, SHA-256 pins, download URLs, default roots, ports, and env key names stay consistent across `cosmo_host/deploy/agentos.sh`, `cosmo_host/deploy/rivet.sh`, and the env consumers not shown here.
- Check env-file rewriting in `cosmo_host/deploy/agentos.sh`, `cosmo_host/deploy/rivet.sh`, `cosmo_host/deploy/release.sh`, and `cosmo_host/deploy/guests/install.sh` for preservation of unrelated lines, file mode, and ownership after edits.
- Check health criteria in `cosmo_host/deploy/cosmo-host-health.sh` and `cosmo_host/deploy/release.sh` separately: they grep different `/ready` fields, so a change to the `/ready` payload can affect one without the other.
- Check cleanup ordering in failure paths: `.part` removal, temporary executor handling, rollback symlink restoration, and the uninstall loops in `cosmo_host/deploy/guests/install.sh`.
- Check that changes to `cosmo_host/deploy/distro/manifest.py` validation, chunking, framing, or sorted measurement preserve the manifest entry shape consumed by `judge`.

<!-- openwiki:generated -->

## Files

- `cosmo_host/deploy/agentos.sh`
- `cosmo_host/deploy/cosmo-host-alert.sh`
- `cosmo_host/deploy/cosmo-host-health.sh`
- `cosmo_host/deploy/distro/build.sh`
- `cosmo_host/deploy/distro/manifest.py`
- `cosmo_host/deploy/guests/install.sh`
- `cosmo_host/deploy/release.sh`
- `cosmo_host/deploy/rivet.sh`
