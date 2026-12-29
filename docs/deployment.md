# Deployment

## Building

The estate's toolchains live under `/data/dev` on the Texas host and are
put on the path by sourcing `/data/dev/env.sh` — the same file the systemd
unit sources, so a shell build and the service build see one toolchain.

- **Host:** `cd cosmo_host && mix deps.get && mix compile`. The Rust NIFs
  and crates build through Rustler/cargo as part of the mix build.
- **Kernel:** Bazel (`MODULE.bazel`, `BUILD.bazel` at the root; the kernel
  has its own module). The lockfile regeneration command is
  `bazel mod deps --lockfile_mode=update` (see `.bazelrc`). The kernel
  suite runs via `kernel/toolchain/test.sh`.
- **Ports:** the turn and verify ports are cargo binaries from the
  `cosmo_kernel` crate, installed into `cosmo_host/priv/native/` by the
  release build (below).

## Releasing the host

`cosmo_host/deploy/release.sh [ref]` (default `main`) is the release path.
It builds from the project folder on the host
(`/data/administrator/src/repos/Cosmo`, or `COSMO_HOST_SOURCE`), not from
GitHub, and copies **committed history only**: uncommitted edits there cannot
reach the live host. Bring the folder's `main` up to date first. It:

1. resolves the ref in that folder and clones it at that commit into
   `/data/opt/cosmo-host/releases/<sha12>`;
2. builds there: `mix deps.get`, `mix compile`, and a release cargo build
   of `cosmo_turn_port` and `cosmo_verify_port`, installed into
   `priv/native/`;
3. points the `current` symlink at the new release and restarts
   `cosmo-host.service`;
4. health-gates the result: `/health` must answer `"status":"ok"` with
   `"native":"loaded"`. If it does not, the release is rolled back to the
   previous `current`.

A merge is not a deployment: code reaches the live host only through this
script, at the ref it is given.

## The service

`cosmo_host/deploy/cosmo-host.service` runs the host with its working
directory at `/data/opt/cosmo-host/current/cosmo_host`, an environment file
at `~/.omega-host/env` (the path predates the Cosmo naming and is kept), and
`/data/dev/env.sh` sourced for the toolchain and `COSMO_CONNECTOR_ALLOW`.

Runtime configuration is environment-driven (`cosmo_host/config/runtime.exs`):
`PORT` (default 4000) for the web surface, the `WANDA_*` family for the
delegation client (see [The Wanda delegation client](wanda.md)), and the
ledger's credential file path for Databend (see
[The dataplane](dataplane.md)).

## The AgentOS side machine

Two commands, on the host, as the service user:

```sh
cosmo_host/deploy/agentos.sh    # no sudo, restarts nothing
cosmo_host/deploy/release.sh    # asks for sudo to restart cosmo-host
```

`agentos.sh` downloads the pinned sidecar and coreutils package into
`/data/administrator/agentos`, checks their SHA-256, makes the shared folder
and writes `COSMO_AGENTOS_SHARED`, `_SIDECAR` and `_SOFTWARE` to
`~/.omega-host/env`. `release.sh` builds the port and restarts the host, which
then serves the `agentos_*` tools (see `cosmo_host/priv/spec/agentos/SPEC.md`).
To turn it off, remove those three lines and restart.

The VM runs inside the host service: it has no cgroup limit of its own. The
tools are not on the connector allowlist.

## Estate tools

Vercel, Railway and machine-status tools. Each vendor stays off until its
token and projects are both in `~/.omega-host/env`; restart to apply.

| Setting | Value |
| --- | --- |
| `COSMO_VERCEL_TOKEN` | a Vercel access token |
| `COSMO_VERCEL_PROJECTS` | project names, comma separated |
| `COSMO_VERCEL_TEAM_ID` | the team, if the projects belong to one |
| `COSMO_RAILWAY_TOKEN` | a Railway account or team token |
| `COSMO_RAILWAY_PROJECTS` | `name=project-id`, comma separated |
| `COSMO_ESTATE_UNITS` | systemd units `infra_vps_units` reads by default |

`web_vercel_promote`, `web_vercel_rollback` and `infra_railway_redeploy` change
production and need approval. The request shapes follow the vendors' published
API; they have been run against a local stand-in only, not the live services.

## The health watchdog

A BEAM that answers with errors is still "up" to systemd, so the host has a
watchdog of its own: `cosmo-host-health.timer` runs
`cosmo-host-health.sh`, which probes `/health` and counts consecutive
failures; after `HEALTH_FAILS` (default 3) failed probes in a row it
restarts the service with `try-restart` — a host an operator stopped on
purpose stays stopped. The health body must carry both `"status":"ok"` and
`"native":"loaded"`: a host whose native layer failed to load is not
healthy, however politely it answers.
