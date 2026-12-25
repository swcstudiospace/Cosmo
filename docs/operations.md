# Operations — production runbook

How Cosmo runs in production on the Texas estate server, how to
check it, stop it, relaunch it, and roll it back. Written against
the production arrangement in force at the 2026-12-24 rename.

![Texas production topology: the main checkout serving cosmo_host/ as a nohup mix phx.server process on loopback :4000, worktrees under .wt/ for all programme work, the /data/dev/env.sh toolchain (OTP 29 / Elixir 1.20.5), the Texas data plane, and the Muse connector helper reaching the host over the estate SSH switch with the token at ~/.omega-host/connector-token](assets/operations-texas-topology.png)

*Texas production topology. SVG source: [assets/operations-texas-topology.svg](assets/operations-texas-topology.svg).*

## Production home

| Fact | Value |
|---|---|
| Server | Texas dedicated server (the estate home; the VPS is legacy/rollback only) |
| Checkout | `/home/administrator/src/repos/Cosmo` on Texas — one folder, named `Cosmo` |
| Production serves from | The **main checkout**: `/home/administrator/src/repos/Cosmo/cosmo_host/` |
| Host directory | `cosmo_host/` (OTP app `:cosmo_host`) |
| Log | `/tmp/cosmo-prod.log` |
| Supervision | A unit ships at `cosmo_host/deploy/cosmo-host.service` ([Run under systemd](#run-under-systemd)). Until it is installed, production is a `nohup mix phx.server` process that nothing restarts if it dies |

**Never work in the main checkout.** It is production's home. All
programme work happens in worktrees inside the folder
(`/home/administrator/src/repos/Cosmo/.wt/<name>`), landed by PR to `main`.
In the commands below `~/src/repos/Cosmo` is shorthand for that same
`/home/administrator/src/repos/Cosmo` (the `administrator` user's home);
`readlink /proc/<pid>/cwd` prints the absolute form, so the cwd proof
must use the absolute path, not `~`.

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

## Stop-before-pull — the standing rule

**Never pull (or rename, or move) under a live BEAM.** The
directory-rename lesson of the rename programme's PR3: a checkout
that a running production process serves from must be stopped
before its tree changes underneath it. The sequence for any update
to the main checkout is always: stop → update → relaunch → verify.
No exceptions for "small" pulls.

## Relaunch procedure

```bash
# 1. Stop the running host (find it first; there is no unit to stop)
pgrep -af "phx.server"        # candidates only — do not kill from this alone
# For each candidate BEAM (beam.smp) PID, prove it is production before signalling:
ps -o pid,ppid,lstart,cmd -p <pid>
tr '\0' ' ' < /proc/<pid>/cmdline; echo
readlink /proc/<pid>/cwd      # must be /home/administrator/src/repos/Cosmo/cosmo_host (main checkout)
# Its cmdline must be the cosmo_host phx.server BEAM and its cwd must be
# exactly that directory — not a .wt/ worktree or any other server.
# Record its identity now — start time (lstart) included, so a PID reused
# within the grace period is not mistaken for it:
orig_lstart=$(ps -o lstart= -p <pid>)
orig_cmd=$(tr '\0' ' ' < /proc/<pid>/cmdline)
# If there is no such PID, more than one, or any mismatch: STOP; do not
# kill anything and do not pull. Resolve the owner first.
kill -TERM <pid>              # graceful first
for i in $(seq 1 30); do kill -0 <pid> 2>/dev/null || break; sleep 1; done
# Escalation is NEVER based on PID existence (kill -0) alone: a reused PID
# or a slow graceful shutdown would SIGKILL an unrelated process. Only if
# the PID still exists after the 30s timeout, re-prove identity in the same
# command sequence and eyeball the re-run ps output before any KILL:
if kill -0 <pid> 2>/dev/null; then
  ps -o pid,ppid,lstart,cmd -p <pid>    # must show the same lstart/cmd as recorded above
  now_lstart=$(ps -o lstart= -p <pid> 2>/dev/null)
  now_cmd=$(tr '\0' ' ' < /proc/<pid>/cmdline 2>/dev/null)
  now_cwd=$(readlink /proc/<pid>/cwd 2>/dev/null)
  if [ "$now_lstart" = "$orig_lstart" ] && [ "$now_cmd" = "$orig_cmd" ] && [ "$now_cwd" = "/home/administrator/src/repos/Cosmo/cosmo_host" ]; then
    kill -KILL <pid>   # only reached on exact identity match (lstart+cmdline+cwd), identical PID
    # SIGKILL delivery is asynchronous — poll bounded, as for TERM above,
    # until the PID disappears before the still-alive abort below:
    for i in $(seq 1 30); do kill -0 <pid> 2>/dev/null || break; sleep 1; done
  else
    echo "identity changed or process gone — do NOT kill, abort pull"; exit 1
  fi
fi
kill -0 <pid> 2>/dev/null && { echo "production BEAM still alive — abort pull"; exit 1; }
# Verify gone before step 2: no production BEAM left for that cwd.
# pgrep -af lists cmdlines, not cwd — prove cwd per candidate, as in step 1:
for cand in $(pgrep -f "phx.server"); do
  cand_cwd=$(readlink /proc/$cand/cwd 2>/dev/null)
  echo "candidate $cand cwd: $cand_cwd"
  if [ "$cand_cwd" = "/home/administrator/src/repos/Cosmo/cosmo_host" ]; then
    echo "production BEAM still serving $cand_cwd — abort pull"; exit 1
  fi
done

# 2. Update the main checkout (only now — never under a live BEAM)
cd ~/src/repos/Cosmo || exit 1
git pull --ff-only            # or the recorded rollback step, below

# 3. Relaunch from the host directory, on the estate toolchain
source /data/dev/env.sh
cd ~/src/repos/Cosmo/cosmo_host || exit 1
nohup mix phx.server > /tmp/cosmo-prod.log 2>&1 &

# 4. Verify
curl -s http://127.0.0.1:4000/health    # status ok, app cosmo_host, native loaded
tail -50 /tmp/cosmo-prod.log            # boot clean, no crash loop
```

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

## Run under systemd

Installing the unit is a one-time, operator-run step. Stop the `nohup` process
first with the [relaunch procedure](#relaunch-procedure), then:

```bash
sudo cp ~/src/repos/Cosmo/cosmo_host/deploy/cosmo-host.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now cosmo-host
systemctl status cosmo-host
curl -s http://127.0.0.1:4000/health
```

Once installed, stop-before-pull is `sudo systemctl stop cosmo-host`, pull,
`sudo systemctl start cosmo-host`, then the health check. systemd restarts the
host if it crashes.

## Rollback procedure

1. Stop the host (as above).
2. In `~/src/repos/Cosmo`, check out the last-known-good commit:
   `git checkout <recorded-good-sha>` (or reset the branch to it,
   per the programme record for the change being rolled back).
3. Relaunch (as above) and verify `/health`.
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
