# Operations — production runbook

How Cosmo runs in production on the Texas estate server, how to
check it, deploy it and roll it back. Since 2026-12-27 it serves a
release copy under systemd.

![Texas production topology: cosmo-host.service serving a release copy from /data/opt/cosmo-host on loopback :4000, the source checkout read only by the gate and scan tools, the /data/dev/env.sh toolchain (OTP 29 / Elixir 1.20.5), the Texas data plane, and the Muse connector helper reaching the host over the estate SSH switch with the token at ~/.omega-host/connector-token](assets/operations-texas-topology.png)

*Texas production topology. SVG source: [assets/operations-texas-topology.svg](assets/operations-texas-topology.svg).*

## Production home

| Fact | Value |
|---|---|
| Server | Texas dedicated server (the estate home; the VPS is legacy/rollback only) |
| Source checkout | `/home/administrator/src/repos/Cosmo` — branch work; the `qua_*` gate and scan tools read it (`COSMO_APP_ROOT`) |
| Production serves from | `/data/opt/cosmo-host/current/cosmo_host`, a release copy built by `cosmo_host/deploy/release.sh` |
| Host directory | `cosmo_host/` (OTP app `:cosmo_host`) |
| Log | `journalctl -u cosmo-host` |
| Supervision | `cosmo-host.service` (`Restart=always`, started at boot) and `cosmo-host-health.timer` ([Supervision](#supervision)) |

The live server never reads the source checkout, so switching branches,
editing or testing there cannot reach it. The `qua_*` gate and scan tools
do read it, so they report on whatever is checked out when they run.

## Toolchain — the env.sh rule

Production builds and runs on the estate toolchain, not the system
default:

```bash
source /data/dev/env.sh   # OTP 29 / Elixir 1.20.5
```

The system OTP 27 **fails at boot on xmerl**. Any launch, relaunch
or manual `mix` work against production that skips `env.sh` will
fail for this reason — check the toolchain before suspecting the
code.

## Health check

```bash
curl -s http://127.0.0.1:4000/health
```

Expected shape (`CosmoHostWeb.HealthController` — liveness of the
host itself: no model, no plane, just the BEAM):

```json
{
  "status": "ok",
  "app": "cosmo_host",
  "version": "0.1.0",
  "node": "<node name>",
  "native": "loaded",
  "time": "<ISO-8601>"
}
```

`native` must read `loaded` (the `cosmo_native` NIF reporting its
kernel version); `error` / `not_loaded` means the host is up but
its Rust core is not — treat that as not healthy.

## Deploying a release

```bash
cd /home/administrator/src/repos/Cosmo/cosmo_host
deploy/release.sh            # main, or: deploy/release.sh <sha or tag>
```

The script clones (or reuses) `/data/opt/cosmo-host/releases/<sha>`, checks
out the commit, fetches dependencies and compiles on the estate toolchain,
points `/data/opt/cosmo-host/current` at it, restarts `cosmo-host` and waits
about three minutes for `/health` to report `status: ok` and `native: loaded`.
If it does not, the script points `current` back at the previous release,
restarts and exits 1. It needs `gh` signed in and `sudo` for `systemctl`.
Old releases are not pruned.

Never `git pull` inside a release directory: a release is replaced, not
updated in place.

## Operator token

Every route but `/health` needs the operator token: a bearer header on the
API, HTTP Basic (any user, token as password) on the console. Create it once
on the host, before the relaunch that first requires it:

```bash
cd ~/src/repos/Cosmo/cosmo_host && source /data/dev/env.sh
mix cosmo.operator_token          # writes ~/.omega-host/operator-token, mode 600
```

A missing, empty or group/world-readable token file means the operator routes
answer 404. Rotate with `--force`; console sessions, including open pages, end
with the old token within seconds.

## Supervision

`cosmo-host.service` runs the current release: `Restart=always`, started at
boot, at most 20 starts in 10 minutes, logs in the journal. Host settings go
in `~/.omega-host/env` (one `KEY=value` per line, mode 600).
`cosmo-host-health.timer` probes `/health` every 60 seconds and restarts the
service after three failures in a row, so a live BEAM that serves errors is
replaced too. A service an operator stopped stays stopped.

Installing is a one-time, operator-run step:

```bash
cd /home/administrator/src/repos/Cosmo/cosmo_host/deploy
sudo install -m 644 cosmo-host.service cosmo-host-health.service cosmo-host-health.timer /etc/systemd/system/
sudo install -D -m 755 cosmo-host-health.sh /usr/local/lib/cosmo-host/cosmo-host-health.sh
sudo install -d -o administrator -g administrator /data/opt/cosmo-host
sudo systemctl daemon-reload
./release.sh                 # builds the first release and starts the service
sudo systemctl enable cosmo-host
sudo systemctl enable --now cosmo-host-health.timer
```

Check it with `systemctl status cosmo-host cosmo-host-health.timer` and the
[health check](#health-check). Stop it with `sudo systemctl stop cosmo-host`.

## Rollback procedure

`release.sh` rolls back by itself when a new release fails its health check.
To roll back a release that passed it:

1. Pick the last good release: `ls -t /data/opt/cosmo-host/releases`.
2. `ln -sfn /data/opt/cosmo-host/releases/<sha> /data/opt/cosmo-host/current`
3. `sudo systemctl restart cosmo-host`, then the [health check](#health-check).
4. Record the rollback — what was rolled back, to which SHA, and
   why — in the programme record (`.planning/`) in the same run.
   An unrecorded rollback is an undiscovered state change.

## Connector token contract

The Cosmo connector reaches the host through its helper over the
estate SSH switch; the host binds loopback only. The connector
token lives at:

```
~/.omega-host/connector-token
```

**The name is intentionally kept.** It is an external file contract
surviving the omega→cosmo rename: the token stays at that path, and
no rename wave moves it. As read in-tree (no receipt for this claim
is included in this PR — treat as unverified from the PR alone and
re-check the cited files before relying on it):
`cosmo_host/config/config.exs` sets `CosmoHost.ConnectorSurface`
`token_path: "~/.omega-host/connector-token"`, and
`CosmoHostWeb.Plugs.ConnectorAuth`
(`cosmo_host/lib/cosmo_host_web/plugs/connector_auth.ex`) reads that
path (its default, if unconfigured) at call time. Neither cited file
sets a `~/.cosmo-host/` token path; this doc makes **no whole-tree
absence claim** — a config override, test fixture, or deployment
script elsewhere could still reference one, so operators check the
`~/.omega-host/` file above and grep before relying on absence
elsewhere. The token's value never leaves the server
and is never logged, echoed, or committed.

The token file must be a regular file (not a symlink) closed to group and
others (`chmod 600`); otherwise the connector routes answer 404.

### Connector scope

By default the connector token holds only `qua_supply_chain_check`,
`skill_read`, `omega_capacity` and `cron_jobs_list`. Everything else answers 403
and is left out of `GET /connector/tools`: the sensitive reads
(`qua_secret_scan`, `lead_doctor`, `lead_brief`, `lead_roster_status`,
`lead_receipt_check`, `durable_status` and the `ult_*` reads), `qua_gates_run`,
`forge_run`, `dispatch` and promoted forged tools. To opt in, name them when
starting the host:

```bash
COSMO_CONNECTOR_ALLOW=dispatch,forge_run mix phx.server
```

## Realm pre-flight — before coding, every resumption

No coding happens in this repo from a Muse session until the
Realm binding pre-flight passes **for that resumption**:

- Workspace: `/home/administrator/src/repos/Cosmo` on Texas.
- The binding must evidence **this Muse application arriving over
  SSH as Realm host `muse-ssh`**, attaching to the workspace's
  sandbox — never a local agent on the server.
- A probe PASS receipt is filed in the programme evidence before
  coding; a FAIL means **no coding** — no plain-SSH or worktree
  fallback substituted silently.
- A PASS does not carry forward: each resumption of a coding lane
  re-proves.

## Related records

- [Retired infrastructure](retired-infrastructure.md) — what was
  removed from the estate, when, and what replaced it.
- [`session-provider/deploy/RESTORE.md`](../session-provider/deploy/RESTORE.md)
  — restore procedure for the Session Provider deployment (a
  separate component, on the bridge VM).
- Gates before any merge: [Gates and receipts](gates-and-receipts.md).
