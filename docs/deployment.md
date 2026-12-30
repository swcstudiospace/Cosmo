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
3. writes a `SECRET_KEY_BASE` into `~/.omega-host/env` (mode 600) if it has
   none, points the `current` symlink at the new release and restarts
   `cosmo-host.service`;
4. health-gates the result: `/health` must answer `"status":"ok"` with
   `"native":"loaded"`, and `/ready` must report `"agent_supervisor":"ok"` with
   neither `journal` nor `turn_core` down. Otherwise the release is rolled back
   to the previous `current`.

A merge is not a deployment: code reaches the live host only through this
script, at the ref it is given.

### First deploy of v27

1. Install the changed units and scripts and enable linger (below). `release.sh`
   installs none of them.
2. In `~/.omega-host/env` (mode 600), add what you want to use: alerts, tracker
   tokens, webhook actors (tables below). All are optional.
3. For webhooks, write the secret files (mode 600) and forward `/hooks/*`
   through the ingress (see "Unblocking a session").
4. Bring the project folder's `main` up to date and run `release.sh`.

## The service

`cosmo_host/deploy/cosmo-host.service` runs the host with its working
directory at `/data/opt/cosmo-host/current/cosmo_host`, an environment file
at `~/.omega-host/env` (the path predates the Cosmo naming and is kept), and
`/data/dev/env.sh` sourced for the toolchain and `COSMO_CONNECTOR_ALLOW`.
It runs with `MIX_ENV=prod`, so errors show no stack traces and the VM exits
(and systemd restarts it) if the application stops. The build is a prod build.

`release.sh` installs no units. After a change under `deploy/`, install them
by hand:

```sh
cd cosmo_host/deploy
sudo install -m 644 cosmo-host.service cosmo-host-alert@.service \
  cosmo-host-health.service cosmo-host-health.timer /etc/systemd/system/
sudo install -D -m 755 -t /usr/local/lib/cosmo-host/ cosmo-host-health.sh cosmo-host-alert.sh
sudo loginctl enable-linger administrator   # the job limits need the user's systemd
sudo systemctl daemon-reload
```

Install `cosmo-actors.service` and `cosmo-rivet-engine.service` the same way
where `rivet.sh` has set those up. When moving an existing dev-mode host to this
unit, install the new unit and then run `release.sh`: it writes the secret,
builds for prod and restarts.

| Setting | Value |
| --- | --- |
| `SECRET_KEY_BASE` | signs the console's cookies; written by `release.sh` |
| `PHX_HOST` | the public host name, if the console has one |
| `PHX_CHECK_ORIGIN` | comma-separated LiveView origins, replacing localhost, 127.0.0.1 and `PHX_HOST` |
| `COSMO_ALERT_WEBHOOK_URL` | where to post when systemd gives up on a unit, or a session is given up, held or left waiting |
| `COSMO_DRAIN_MS` | how long a stopping host waits for running tool calls (default 45000); keep it under the unit's `TimeoutStopSec` (60 s) |
| `COSMO_BOARD_CANONICAL` | `space` or `host`: which board is writable (see [Operations](operations.md)) |
| `COSMO_JOB_MEMORY_MAX`, `COSMO_JOB_TASKS_MAX` | per-command limits of the shell and job tools (default `8G`, 4096) |
| `COSMO_LSP_ROOTS` | colon-separated directories language servers may work in (default: the agent workspace) |

Plain HTTP on any name but localhost and 127.0.0.1 is redirected to HTTPS.

Each shell or job command runs in a transient user scope with those limits.
Where the user's systemd cannot make one, the shell and job tools are absent.
Language servers run in the same jail: no network, so dependencies must already
be fetched. Readable there: the toolchain directories under `/data/dev`
(`lsp_ro_binds` in `cosmo_host/config/config.exs`), the `COSMO_LSP_ROOTS` entry
holding the workspace, the directory a linked server executable really lives in,
and for ElixirLS its `Mix.install` cache (`MIX_INSTALL_DIR`, default
`~/.cache/mix/installs`), which `/data/dev/setup.sh` fills.

Runtime configuration is environment-driven (`cosmo_host/config/runtime.exs`):
`PORT` (default 4000) for the web surface, the `WANDA_*` family for the
delegation client (see [The Wanda delegation client](wanda.md)), and the
ledger's credential file path for Databend (see
[The dataplane](dataplane.md)).

## Nomad and Kata deployment

Cosmo can run as a Nomad-scheduled Kata Ubuntu VM on the same host, with a
dedicated `cosmo-nomad` agent (datacenter `cosmo`, `http://127.0.0.1:5646`)
beside Wanda's `wanda-nomad` agent, which is left untouched. Databend,
Iceberg and a dedicated NATS JetStream job (`cosmo-nats`) run as Nomad
jobs; the existing `omega-plane-nats` service stays for other services,
and there is no Kafka/brod. The VM has its own Tailscale
interface and, when enabled, the public address `69.30.247.196`. The
design is in [deploy-nomad.md](deploy-nomad.md); the step-by-step install,
cutover and rollback, with an operator gate on every changing step, is the
[Nomad runbook](runbook-nomad.md).

`release.sh` is unchanged: it remains the release path into
`/data/opt/cosmo-host/current`, which the VM mounts. The VM mirrors the
prod host environment (`MIX_ENV=prod`, `/data/dev/env.sh`, and
`~/.omega-host` for env, journals and operator token). Tool output streams
and the Solana devnet Merkle anchor stay off until enabled in that env (see
[Operations](operations.md)).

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

## Session progress on GitHub and Plane

A session with work links reports its state, what it waits for and how to
resume it: one comment on a linked GitHub issue or pull request, and one
sub-issue under a linked Plane issue. It is brought up to date after each turn
and at least every minute, and a failed write is tried again. Tool arguments and
transcripts are never sent. Each tracker stays off until its settings are in
`~/.omega-host/env`; restart to apply.

| Setting | Value |
| --- | --- |
| `COSMO_GITHUB_TOKEN` | a GitHub token that may write issue comments |
| `COSMO_PLANE_TOKEN` | a Plane API key |
| `COSMO_PLANE_WORKSPACE` | the workspace slug |
| `COSMO_PLANE_URL` | the API origin of a self-hosted Plane (default `https://api.plane.so`) |

## Unblocking a session from GitHub or Plane

The host takes signed webhooks at `/hooks/github` and `/hooks/plane`. A comment
on an issue or pull request a session is linked to reaches it: `/cosmo approve
<call_id>`, `/cosmo deny <call_id>`, `/cosmo answer <question_id> <text>`,
`/cosmo resume`, or any other text as an input. A GitHub issue labelled `cosmo`
becomes an intake work order, and acknowledging it comments on the issue (with
`COSMO_GITHUB_TOKEN`). A plain comment to a given-up session is refused until
`/cosmo resume`. With accounts listed below, the report a linked session posts
names the comment that answers or resumes it.

| Setting | Value |
| --- | --- |
| `~/.omega-host/github-webhook-secret` | the webhook's secret (the same string set on GitHub), mode 600; without it the route answers 404 |
| `~/.omega-host/plane-webhook-secret` | the same for Plane |
| `COSMO_HOOK_GITHUB_ACTORS` | GitHub logins that are heard, comma separated; unset, nobody |
| `COSMO_HOOK_PLANE_ACTORS` | Plane user ids that are heard, comma separated |

A listed account has the operator's authority, including approving tool calls.
On GitHub choose content type `application/json` and the events "Issue comments"
and "Issues"; on Plane, "Issue comments". Plane webhooks also need the Plane
tracker settings, to turn an issue's id into its key.

The host listens on loopback, so GitHub and Plane reach it only through an
ingress (a tunnel or reverse proxy). Forward `/hooks/*` and nothing else.

## The health watchdog

A BEAM that answers with errors is still "up" to systemd, so the host has a
watchdog of its own: `cosmo-host-health.timer` runs
`cosmo-host-health.sh`, which probes `/health` and `/ready` (a dead agent engine
or turn core counts as a failure) and counts consecutive failures; after `HEALTH_FAILS` (default 3) failed probes in a row it
restarts the service with `try-restart` — a host an operator stopped on
purpose stays stopped. A unit systemd has given up on (20 starts in 10 minutes)
is reset and started again. Giving up, and only that, runs
`cosmo-host-alert@.service`, which posts `{unit, host, time}` to
`COSMO_ALERT_WEBHOOK_URL`; a release that never boots alerts once per cycle. The health body must carry both `"status":"ok"` and
`"native":"loaded"`: a host whose native layer failed to load is not
healthy, however politely it answers.
