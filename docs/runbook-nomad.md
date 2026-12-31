# Nomad and Kata runbook

How Cosmo moves from the host unit to a Nomad-scheduled Kata Ubuntu VM on
the Texas server, with Databend, Iceberg and NATS JetStream jobs. The design is
in [deploy-nomad.md](deploy-nomad.md); the host service and environment
stay as described in [Deployment](deployment.md).

Run every command from the repo root (`/home/administrator/src/repos/Cosmo`).
The deployment uses a dedicated `cosmo-nomad` agent (datacenter `cosmo`,
ports 5646–5648, data dir `/var/lib/cosmo-nomad`); Wanda's `wanda-nomad`
agent on 4646–4648 and `/etc/nomad.d/wanda.hcl` are a different agent and
are never touched. Every `nomad` call below carries
`-address=http://127.0.0.1:5646` (or export
`NOMAD_ADDR=http://127.0.0.1:5646`).

Steps marked **gate** change the live service, network or data and wait for
operator approval (HITL cards `ut-nomad-e33cd808`). Each step names its
revert: run the revert before repeating a step.

## 0. Preflight

Read-only, no gate, no arguments.

```sh
cosmo_host/deploy/nomad/preflight.sh
```

It prints `PASS|FAIL|WARN  <check>: detail` for the Kata binaries,
`/dev/kvm`, Nomad version, ports 5646/5647/5648 free, `eno1` at
`69.30.247.163/25`, default gateway `69.30.247.129` on `eno1`, Tailscale
running at `100.93.222.46`, and docker and containerd active. A healthy host
prints `PASS` for those nine required checks, plus `PASS` or `WARN` for the
preparation checks (`cni plugins`, `docker kata-linux`, `release copy`,
`data dirs`, Tailscale-only: retired `.196` address, host bridge `cosmo-br0`).
It exits 0 with zero `FAIL` (WARN allowed) and 1 on any `FAIL`; stop at the
first `FAIL`.

`WARN` lines are not fatal: missing CNI plugins (host-local, portmap, bridge,
loopback in `/opt/cni/bin`, `/usr/lib/cni` or `/usr/libexec/cni`), a missing
docker `kata-linux` runtime, the release copy missing `mix.exs`,
`/data/nomad-cosmo` absent, the retired public address `69.30.247.196`
assigned on the host, or the host bridge `cosmo-br0` absent (best-effort,
bridge is created by the CNI plugin when the VM starts). Clear the CNI plugin
and `kata-linux` runtime warnings before step 5.

Revert: none (nothing is written).

## 1. Install the cosmo-nomad agent

**Gate.**

```sh
sudo install -d -m 0755 /etc/cosmo-nomad.d /etc/cosmo-nomad.d/cni
sudo install -m 0644 cosmo_host/deploy/nomad/agent/cosmo-nomad.service \
  /etc/systemd/system/cosmo-nomad.service
sudo install -m 0644 cosmo_host/deploy/nomad/agent/cosmo-nomad.hcl \
  /etc/cosmo-nomad.d/cosmo-nomad.hcl
sudo install -m 0644 cosmo_host/deploy/nomad/agent/cosmo-vm.conflist \
  /etc/cosmo-nomad.d/cni/cosmo-vm.conflist
sudo systemctl daemon-reload
sudo systemctl enable --now cosmo-nomad.service
```

The unit runs `nomad agent -config /etc/cosmo-nomad.d`, which reads the
directory; the client's CNI config dir is `/etc/cosmo-nomad.d/cni` and CNI
path `/opt/cni/bin:/usr/lib/cni:/usr/libexec/cni`.

Verify:

```sh
systemctl is-active cosmo-nomad.service
nomad server members -address=http://127.0.0.1:5646
nomad node status -address=http://127.0.0.1:5646
systemctl is-active wanda-nomad.service   # untouched
```

Revert:

```sh
sudo systemctl disable --now cosmo-nomad.service
sudo rm -f /etc/systemd/system/cosmo-nomad.service \
  /etc/cosmo-nomad.d/cosmo-nomad.hcl /etc/cosmo-nomad.d/cni/cosmo-vm.conflist
sudo rmdir /etc/cosmo-nomad.d/cni /etc/cosmo-nomad.d 2>/dev/null || true
sudo systemctl daemon-reload
```

`/var/lib/cosmo-nomad` is left in place unless the agent is being
decommissioned (`sudo rm -rf /var/lib/cosmo-nomad`). Never stop, disable
or remove `wanda-nomad.service` or edit `/etc/nomad.d/wanda.hcl`.

## 2. Run the data and event jobs

**Gate.** The job files carry no variables; each job is in
`cosmo_host/deploy/nomad/jobs/`. The only node gate is metadata in
`/etc/cosmo-nomad.d/cosmo-nomad.hcl`:

```hcl
meta {
  cosmo_iceberg_rehome = "false"
}
```

`cosmo-iceberg` constrains on `cosmo_iceberg_rehome = true`. Flip it to
`"true"` and `sudo systemctl restart cosmo-nomad` only with operator
approval. `cosmo-databend`, `cosmo-nats` and `cosmo-host` are not
node-gated (submission itself is the gate).

### Host directories

Create the bind-mount directories before submitting jobs; `nats` runs as
uid 1000 and PostgreSQL (iceberg) as uid 70:

```sh
sudo install -d -m 0755 /data/nomad-cosmo/databend/meta \
  /data/nomad-cosmo/databend/data /data/nomad-cosmo/objectstore
sudo install -d -m 0755 -o 1000 -g 1000 /data/nomad-cosmo/nats
sudo install -d -m 0700 -o 70 -g 70 /data/nomad-cosmo/iceberg/pg
```

### Secrets (Nomad variables, never in the repo)

```sh
nomad var put -address=http://127.0.0.1:5646 \
  nomad/jobs/cosmo-databend/credentials root_password=<value>
nomad var put -address=http://127.0.0.1:5646 \
  nomad/jobs/cosmo-iceberg/polaris-bootstrap credentials=<value>
nomad var put -address=http://127.0.0.1:5646 \
  nomad/jobs/cosmo-iceberg/pg-password password=<value>
nomad var put -address=http://127.0.0.1:5646 \
  nomad/jobs/cosmo-iceberg/s3-credentials \
  access_key=<value> secret_key=<value>
```

The `cosmo-databend` `root_password` is the ledger password from
`~/.omega-bridge/databend-omega.pass` (mode 600; never printed). The
Iceberg values are the existing Polaris, PostgreSQL and S3 credentials,
supplied by the operator. The job templates render env from the
variables; a missing variable leaves the allocation blocked with a
template message.

### cosmo-databend

Plan, then run:

```sh
nomad job validate -address=http://127.0.0.1:5646 \
  cosmo_host/deploy/nomad/jobs/databend.nomad.hcl
nomad job plan -address=http://127.0.0.1:5646 \
  cosmo_host/deploy/nomad/jobs/databend.nomad.hcl
nomad job run -address=http://127.0.0.1:5646 \
  cosmo_host/deploy/nomad/jobs/databend.nomad.hcl
nomad job status -address=http://127.0.0.1:5646 cosmo-databend
```

### cosmo-iceberg

Only when the operator approves re-homing Iceberg: set
`cosmo_iceberg_rehome = "true"` and restart `cosmo-nomad` (above), then:

```sh
nomad job plan -address=http://127.0.0.1:5646 \
  cosmo_host/deploy/nomad/jobs/iceberg.nomad.hcl
nomad job run -address=http://127.0.0.1:5646 \
  cosmo_host/deploy/nomad/jobs/iceberg.nomad.hcl
```

The default is to keep reusing the existing Iceberg stack
(`continuum-polaris`, `continuum-iceberg-pg`, `continuum-seaweedfs`).

### cosmo-nats

The dedicated NATS JetStream job (`cosmo-nats`, group `nats`): image
`nats:2.11-alpine`, server config template at `/etc/nats/nats-server.conf`
(rendered to `local/nats-server.conf` and mounted at `/etc/nats`), JetStream
store `/data/nomad-cosmo/nats:/data/jetstream`, client port 4222 and monitor
port 8222 (`/healthz`). The token file must exist at
`/home/administrator/.omega-host/nats/token` (mode 0600); the template reads
it at render time with Nomad's `file` function (agent config sets
`client.template.disable_file_sandbox = true`), and the token never appears
in the repo or the job file. A missing file makes the template render fail
with the path in the allocation event. A poststart task `streams`
(`natsio/nats-box:latest`) idempotently creates the streams
`CONTINUUM_MACHINES` (subjects `continuum.machine.*`) and `KANBANOS_BRIDGE`
(subjects `kb.>`), ignoring "already exists"; it reads the same token file
bind-mounted at `/run/secrets/nats-token` and connects as
`nats://nats:$TOKEN@nats:4222`. Plan, run, and check the monitor health
endpoint:

```sh
nomad job plan -address=http://127.0.0.1:5646 \
  cosmo_host/deploy/nomad/jobs/nats.nomad.hcl
nomad job run -address=http://127.0.0.1:5646 \
  cosmo_host/deploy/nomad/jobs/nats.nomad.hcl
curl -fsS http://127.0.0.1:8222/healthz
```

The `omega-plane-nats.service` on `127.0.0.1:4422`, used by other estate
services, is left untouched, as are its ports 4222/8422/4422 on the host.
Cosmo keeps its existing Continuum.Flow Gnat path for now (`127.0.0.1:4422`,
token `~/.omega-bridge/nats-plane.token`); NATS JetStream stays and there is
no Kafka/brod.

Verify each job with `nomad job status ... <job>` (all allocations running).

Revert:

```sh
nomad job stop -address=http://127.0.0.1:5646 cosmo-nats
nomad job stop -address=http://127.0.0.1:5646 cosmo-iceberg     # if started
nomad job stop -address=http://127.0.0.1:5646 cosmo-databend
```

Stopping the jobs leaves the existing Iceberg containers and
`substrate-prod-databend` alone.

## 3. Migrate Databend

**Gate.** The ledger is the source of truth. `cosmo-databend` must be
running first. Defaults: source `http://127.0.0.1:18000` (old container),
target `http://127.0.0.1:8000` (Nomad Databend), database `kanbanos_bridge`,
password file `~/.omega-bridge/databend-omega.pass`, source user
`omega_prime`, target user `root`. Other flags: `--source-url`,
`--target-url`, `--database`, `--password-file`, `--source-user`,
`--target-user`, `--force`.

Dry run (reads the source only, writes nothing):

```sh
cosmo_host/deploy/nomad/migrate-databend.sh --dry-run
```

Expected: `DRY RUN: <N> tables, <M> rows in kanbanos_bridge` and a
`table rows=<count>` line per table; exit 0. Check the counts against what
you expect from the ledger before writing.

Real run:

```sh
cosmo_host/deploy/nomad/migrate-databend.sh
```

It creates the target database, exports each table's DDL and rows,
creates the target tables, inserts the rows, and compares row counts per
table. Success prints `OK <table> rows=<n>` for every table; any mismatch
prints `MISMATCH <table> source=<a> target=<b>` and exits nonzero. It
refuses to overwrite a non-empty target table unless `--force` is given
(which truncates that target table before insert).

Leave the old container `substrate-prod-databend` running until the cutover
in step 7 is verified; it is the rollback source and is stopped there, not
removed. Never touch `continuum-polaris`, `continuum-seaweedfs` or
`continuum-iceberg-pg` until a `cosmo-iceberg` re-home is approved.

Revert:

```sh
nomad job stop -address=http://127.0.0.1:5646 cosmo-databend
docker start substrate-prod-databend   # if a completed cutover stopped it
```

The old container keeps its data; Cosmo returns to the old endpoint.

## 4. Build the VM image

No gate; builds a local image and changes no running service. Run
`cosmo_host/deploy/release.sh` first (unchanged) so
`/data/opt/cosmo-host/current/cosmo_host` exists with `_build`.

```sh
cosmo_host/deploy/nomad/vm/build.sh
```

The script takes no arguments, builds with the repo root as context and a
named BuildKit context `release=/data/opt/cosmo-host/current/cosmo_host`
(overridable with `COSMO_RELEASE_DIR`), and tags `cosmo-kata-ubuntu:0.1`.
The Dockerfile copies that release copy to
`/data/opt/cosmo-host/current/cosmo_host` in the image. It refuses if the
release copy lacks `mix.exs` or `_build/prod`, and prints the image tag/id
and that the docker runtime `kata-linux` must run it.

Revert: `docker image rm cosmo-kata-ubuntu:0.1`. Existing allocations keep
running.

## 5. Run the Cosmo VM job (Tailscale-only)

**Gate.** No public IP is needed for this step: the guest uses the private
bridge `cosmo-br0` (`10.99.0.10/24`, NAT) and the tailnet only. There is no
admin API/OAuth credential on this host to mint a per-VM node auth key, so the
job runs `COSMO_TAILSCALE_REQUIRED=0` with no authkey template and no VM
`tailscaled` up. Tailnet ingress uses the host's existing tailnet identity:
`sudo tailscale serve --bg --https=8444 http://10.99.0.10:4000` →
`https://baremetal-jxyc.hedgehog-mooneye.ts.net:8444` (tailnet only).

To give the VM its own node later, create
`~/.omega-host/vm/tailscale-authkey` (mode 0600), restore the Nomad template
reading it into `local/tailscale-authkey` mounted at `/run/secrets` (agent
config sets `client.template.disable_file_sandbox = true`), and set
`COSMO_TAILSCALE_REQUIRED=1` in the job. The key never appears in the repo or
job file.

The job env sets `COSMO_VM_OMEGA_DATABEND_URL=http://100.93.222.46:8000`,
`COSMO_NATS_HOST=100.93.222.46`, `COSMO_NATS_PORT=14222`,
`OMEGA_NATS_TOKEN_PATH=/home/administrator/.omega-host/nats/token`,
`PHX_BIND=0.0.0.0`, `COSMO_TAILSCALE_REQUIRED=0`, `COSMO_JOB_JAIL_PROC_BIND=1`,
`GROKBOT_BRIDGE_URL=http://100.93.222.46:18744`, `COSMO_AGENT_PROVIDER=grokbot`;
host volumes include `cosmo_bridge` (`~/.omega-bridge`, read-only) and the repo
checkouts. The model bridge `grokbot-session-provider` stays bound on loopback
`127.0.0.1:18744`; `agent/cosmo-grokbot-bridge-proxy.service` (socat) publishes
it on `100.93.222.46:18744` for the VM. Host endpoints tcp/8000, tcp/14222 and
tcp/18744 are restricted to `lo`, `tailscale0` and `cosmo-br0` by
`net/tailnet-only.nft` plus the iptables FORWARD accepts for `cosmo-br0` egress
(provider API, DNS):

```sh
sudo nft -c -f cosmo_host/deploy/nomad/net/tailnet-only.nft
sudo cosmo_host/deploy/nomad/net/tailnet-only.sh
# revert: sudo cosmo_host/deploy/nomad/net/tailnet-only-revert.sh
```

`net/deny-inbound.nft` was written for a tailscale0-in-VM design; it is
optional now and is not applied by default (if applied it must allow the host
gateway `10.99.0.1` on `eth0`).

```sh
nomad job plan -address=http://127.0.0.1:5646 \
  cosmo_host/deploy/nomad/jobs/cosmo.nomad.hcl
nomad job run -address=http://127.0.0.1:5646 \
  cosmo_host/deploy/nomad/jobs/cosmo.nomad.hcl
nomad job status -address=http://127.0.0.1:5646 cosmo-host
```

The job's group uses `network { mode = "cni/cosmo-vm" }` and sets no
`config.network_mode`: Nomad creates the CNI network namespace and the
Docker driver joins it automatically. Do not set
`config.network_mode = "cosmo-vm"`; Docker would look for a Docker network
of that name and fail with `network cosmo-vm not found`.

Enter the allocation when it is running (`nomad alloc exec -i -t <alloc-id>
bash`, with `-address=http://127.0.0.1:5646`) and verify inside the VM:

```sh
curl -fsS http://127.0.0.1:4000/health    # "status":"ok" and "native":"loaded"
curl -sS  http://127.0.0.1:4000/ready     # agent_supervisor ok, nothing "down", HTTP 200
ip -br addr show eth0                      # 10.99.0.10/24 on the private bridge
```

From the tailnet: `curl -fsS
https://baremetal-jxyc.hedgehog-mooneye.ts.net:8444/health` and `/ready`.
Do not expect `tailscale status` inside the VM (no VM `tailscaled`).

Then check behaviour end to end:

1. **Shell edit reaches the host.** Open a session (over Tailscale or the
   VM's loopback console) and let its shell tool edit a file in the mounted
   checkout; the same edit is visible on the host at
   `/home/administrator/src/repos/Cosmo`.
2. **Session survives a restart.** Note the session id, restart the
   allocation (`nomad alloc restart -address=http://127.0.0.1:5646
   <alloc-id>`), wait for `/health` and `/ready`, then `GET
   /agent/sessions/<id>`: the session and transcript are still there
   (state is on the `cosmo_state` host volume, `~/.omega-host`).

Revert:

```sh
nomad job stop -address=http://127.0.0.1:5646 cosmo-host
```

Host volumes and session state are kept.

## 6. Public IP 69.30.247.196 (retired)

**No action.** The VM has no public IP. `net/apply.sh` (host macvlan
`cosmo-vm0` on `eno1` with `69.30.247.196/25`, auto-revert timer) is retired
and unused; it is kept only for history and must not be run. The current
network is the private CNI bridge `cosmo-br0` (`10.99.0.10/24`) plus the host
`tailscale serve --bg --https=8444 http://10.99.0.10:4000` route (tailnet
only). `net/tailnet-only.nft` restricts host tcp/8000 and tcp/14222 to `lo`,
`tailscale0` and `cosmo-br0`; apply with
`sudo cosmo_host/deploy/nomad/net/tailnet-only.sh`, revert with
`sudo cosmo_host/deploy/nomad/net/tailnet-only-revert.sh`.

If an old `cosmo-vm0` link is still present, the historical
`sudo cosmo_host/deploy/nomad/net/revert.sh` removes it and verifies the `eno1`
baseline.

## 7. Cut over Cosmo from the host unit to the VM job

**Gate.** Point the public vhost and tailnet serve at the VM, stop the host
unit, and let the running VM job (`cosmo-host`) serve the same state.

```sh
nomad job status -address=http://127.0.0.1:5646 cosmo-host  # running and healthy
# 1. nginx public vhost cosmo.swcstudio.space upstream -> 10.99.0.10:4000, reload nginx
# 2. stop and disable the host unit (so reboot cannot start two Cosmos)
sudo systemctl stop cosmo-host.service
sudo systemctl disable cosmo-host.service
# 3. tailnet ingress for the VM (host tailnet identity)
sudo tailscale serve --bg --https=8444 http://10.99.0.10:4000
```

A stopped host stays stopped: the health watchdog uses `try-restart`, which
does nothing to a stopped unit. Verify `curl -fsS
https://baremetal-jxyc.hedgehog-mooneye.ts.net:8444/health` and `/ready` over
the tailnet, `curl -fsS http://10.99.0.10:4000/health` on the host, host
`127.0.0.1:4000` no longer serving, and `systemctl is-active
cosmo-host.service` reporting `inactive`. Only after that, stop the old
Databend container (stopped, not removed; recoverable with `docker start
substrate-prod-databend`):

```sh
docker stop substrate-prod-databend
```

Revert:

```sh
# 1. restore nginx upstream 127.0.0.1:4000 and reload nginx
# 2. restore tailscale serve to the host
sudo tailscale serve --bg --https=8444 http://127.0.0.1:4000
# 3. stop the VM job and bring the host unit back
nomad job stop -address=http://127.0.0.1:5646 cosmo-host
docker start substrate-prod-databend   # if stopped after the cutover
sudo systemctl enable --now cosmo-host.service
```

The host release `/data/opt/cosmo-host/current` and `~/.omega-host` are
shared; the host unit picks up the same ledger and journals.

### 7.1 Release updates on the VM

`deploy/release.sh` normally restarts the systemd host unit. After the Kata cutover the systemd unit is stopped, so set `COSMO_RELEASE_NO_RESTART=1` to build the release copy and switch `current` only, then rebuild the image and restart the Nomad job:

```sh
COSMO_RELEASE_NO_RESTART=1 cosmo_host/deploy/release.sh main
cosmo_host/deploy/nomad/vm/build.sh
nomad job stop -address=http://127.0.0.1:5646 cosmo-host
nomad job run -detach -address=http://127.0.0.1:5646 \
  cosmo_host/deploy/nomad/jobs/cosmo.nomad.hcl
```

Verify over the tailnet (`https://baremetal-jxyc.hedgehog-mooneye.ts.net:8444/ready`) and via the public vhost; the host systemd unit stays inactive.

## 8. Enable the Solana devnet anchor

**Gate.** Keypair file and env change; the VM restarts to read them.

Write the anchor keypair (a 64-byte Solana keypair JSON array; mode 600)
to `/home/administrator/.omega-host/solana-anchor-keypair.json` — the
`cosmo_state` volume, the same file at the same path inside the VM — then
add to `~/.omega-host/env` (mode 600):

```sh
SOLANA_ANCHOR_KEYPAIR=/home/administrator/.omega-host/solana-anchor-keypair.json
SOLANA_RPC_URL=https://api.devnet.solana.com
COSMO_ANCHOR=on
```

The anchor is off unless `COSMO_ANCHOR=on`; `SOLANA_RPC_URL` defaults to
the devnet endpoint, and the window is one hour (`window_seconds`). Only a
devnet RPC host is accepted. Restart the allocation (`nomad alloc restart
-address=http://127.0.0.1:5646 <alloc-id>`), then verify after the first
closed window: the alloc log shows the Merkle root and signature, and the
signature on devnet (`getTransaction` on the devnet RPC) carries the Memo
`cosmo:<root>` with that root, matching the window's receipts.

Revert: remove `COSMO_ANCHOR=on` (or set `COSMO_ANCHOR=off`) in
`~/.omega-host/env` and restart the allocation. Anchoring stops; the
ledger and sessions are unaffected. Keep the keypair file mode 600.

## Rollback table

| Step | Gate | Revert | What stays |
| --- | --- | --- | --- |
| 0 preflight | no | none | nothing changed |
| 1 cosmo-nomad agent | yes | `systemctl disable --now cosmo-nomad`, remove unit/config/CNI files, `daemon-reload` | `wanda-nomad` and `/etc/nomad.d` untouched; `/var/lib/cosmo-nomad` unless removed |
| 2 data and event jobs | yes | `nomad job stop` each started job (`cosmo-databend`, `cosmo-iceberg`, `cosmo-nats`) | old containers, `/etc/nomad.d`; `omega-plane-nats` untouched |
| 3 Databend migration | yes | `nomad job stop cosmo-databend`; old container stays (or `docker start substrate-prod-databend` if cutover stopped it) | old container data kept |
| 4 VM image | no | `docker image rm cosmo-kata-ubuntu:0.1` | running allocations |
| 5 cosmo VM job | yes | `nomad job stop cosmo-host` | host volumes, sessions, image |
| 6 public IP (retired) | n/a | n/a (history only: `net/revert.sh` removes any stale `cosmo-vm0`) | Tailscale-only private bridge, no public IP |
| 7 Cosmo cutover | yes | `nomad job stop cosmo-host`; `docker start substrate-prod-databend`; `systemctl start cosmo-host.service` | both releases and shared state |
| 8 Solana anchor | yes | remove or turn off `COSMO_ANCHOR=on`; restart allocation | ledger, keypair file |
