# Cosmo on Nomad + Kata (design contract)

This is the declarative, reversible plan for running Cosmo in a Nomad-scheduled
Kata Ubuntu VM on the dedicated Texas host (`baremetal-jxyc`), with Tailscale,
Nomad-local storage jobs and NATS JetStream as the event plane. All files live
under `cosmo_host/deploy/nomad/`; the host systemd service
(`cosmo_host/deploy/cosmo-host.service`) stays installed and untouched as the
rollback path.

## Decisions

- **A separate Nomad agent (`cosmo-nomad`), not `wanda-nomad`.**
  The Wanda agent (`/etc/nomad.d/wanda.hcl`, ports `4646-4648`, ACL+TLS,
  `kata-asterinas` guests) is another control plane. Reusing it would mix the
  Cosmo jobs into Wanda's namespace/ACL policy, expose them through Wanda's
  TLS-only API, and let Wanda guests schedule on the Cosmo node. `cosmo-nomad`
  runs a single server+client on loopback `127.0.0.1:5646-5648`, data dir
  `/data/nomad-cosmo`, datacenter `"cosmo"`, ACL disabled because the API is
  loopback-only on a single-user host, Docker runtime allowlist
  `["kata-linux"]`, and its own CNI config dir `/etc/cosmo-nomad.d/cni`.
  `/etc/nomad.d/wanda.hcl` and ports `4646-4648` are never edited.
- **Tailscale-only, no public IP.**
  Administration and Cosmo's HTTP surface are reached over the tailnet (host
  `100.93.222.46`). The CNI network `cosmo-vm`
  (`agent/cosmo-vm.conflist`) is a private bridge: `cosmo-br0`, static
  `10.99.0.10/24`, gateway `10.99.0.1`, NAT (`ipMasq`), `loopback` and
  `portmap` plugins, DNS `1.1.1.1`. The VM has no public address; the old
  `69.30.247.196/25` macvlan design and `net/apply.sh` (host `cosmo-vm0` on
  `eno1`, auto-revert unit) are retired/unused and kept only for history.
  Tailnet ingress uses the host's existing tailnet identity:
  `sudo tailscale serve --bg --https=8444 http://10.99.0.10:4000` →
  `https://baremetal-jxyc.hedgehog-mooneye.ts.net:8444` (tailnet only).
  There is no admin API/OAuth credential on this host to mint a per-VM node
  auth key, so the VM runs `COSMO_TAILSCALE_REQUIRED=0` with no authkey
  template and no VM `tailscaled` up. To give the VM its own node later:
  create `~/.omega-host/vm/tailscale-authkey` (0600), restore the Nomad
  template reading it into `local/tailscale-authkey` mounted at
  `/run/secrets`, and set `COSMO_TAILSCALE_REQUIRED=1`.
  Host endpoints used by the VM are bound on the tailnet address
  `100.93.222.46`: `cosmo-databend` tcp/8000 (Nomad CNI port mapping) and
  `cosmo-nats` client static host port 14222→4222. `net/tailnet-only.nft`
  (table `inet cosmo_tailnet`, prerouting raw drop) restricts tcp dport
  `{8000, 14222}` to `iifname { lo, tailscale0, cosmo-br0 }`. Apply with
  `sudo cosmo_host/deploy/nomad/net/tailnet-only.sh` (nft table plus iptables
  FORWARD accepts for `cosmo-br0` egress); revert with
  `sudo cosmo_host/deploy/nomad/net/tailnet-only-revert.sh`.
  `net/deny-inbound.nft` was written for a tailscale0-in-VM design; it is
  optional now and must allow the host gateway `10.99.0.1` on `eth0` (or is
  not applied by default).
- **Iceberg reuses the existing continuum stack until re-homed.**
  The default archive stays `continuum-polaris` (`100.93.222.46:18181`),
  `continuum-iceberg-pg` and `continuum-seaweedfs` under `/data/continuum`.
  `jobs/iceberg.nomad.hcl` defines the Nomad Polaris/Postgres/SeaweedFS
  replacement but is gated on node meta `cosmo_iceberg_rehome = "true"`
  (default `"false"` in `cosmo-nomad.hcl`). Only after operator approval of the
  re-home is the meta key flipped (and `cosmo-nomad` restarted); the old
  containers are stopped only after the new catalog is verified.
- **NATS JetStream stays; no Kafka/brod.**
  Run a dedicated `nats-server` with JetStream as Nomad job `cosmo-nats`
  (`jobs/nats.nomad.hcl`): `nats:2.11-alpine`, config template at
  `/etc/nats/nats-server.conf`, JetStream store `/data/nomad-cosmo/nats:/data`,
  ports 4222/8222 (`/healthz`), token read from the 0600 host file
  `/home/administrator/.omega-host/nats/token`, and a one-shot poststart
  streams task creating `CONTINUUM_MACHINES` and `KANBANOS_BRIDGE` idempotently.
  **Do not touch `omega-plane-nats`** (host service) or its ports:
  `127.0.0.1:4222`, tailnet `100.93.222.46:4422` and `:8422`. The host Gnat
  path (`Continuum.Flow` `127.0.0.1:4422`, token
  `~/.omega-bridge/nats-plane.token`) stays for host-side services; the VM
  job uses `cosmo-nats` through `COSMO_NATS_HOST=100.93.222.46` and
  `COSMO_NATS_PORT=14222` with `OMEGA_NATS_TOKEN_PATH` set to the host token
  file.
- **Databend is migrated, not thrown away.**
  `jobs/databend.nomad.hcl` runs `datafuselabs/databend-meta:latest` and
  `datafuselabs/databend-query:latest` (pin digests before relying on them),
  query published on host port 8000 while the legacy
  `substrate-prod-databend` keeps 18000. `migrate-databend.sh` copies
  `kanbanos_bridge` table-by-table and compares row counts, failing loudly on
  any mismatch. The legacy container is stopped (`docker stop`, not removed)
  only after the migration matches and cutover is verified.
- **Cosmo runs in Kata, image built from the prod release copy.**
  `vm/Dockerfile` (Ubuntu 24.04 + Tailscale + nftables) is built by
  `vm/build.sh` as `cosmo-kata-ubuntu:0.1`; the named BuildKit context `release`
  copies `/data/opt/cosmo-host/current/cosmo_host` into the image at the same
  path. `vm/entrypoint.sh` refuses to start unless
  `/home/administrator/src/repos/Cosmo` is a mountpoint owned by
  `1000:1000` and writable, and `/data/dev` is mounted; it brings Tailscale up
  only when `/run/secrets/tailscale-authkey` exists (optional now:
  `COSMO_TAILSCALE_REQUIRED=0` in the job, no key template), then drops to
  `administrator` (uid 1000) and
  runs `source ~/.omega-host/env; source /data/dev/env.sh; MIX_ENV=prod; exec
  mix phx.server` (mirroring `deploy/cosmo-host.service`).

## Configuration keys and secrets

### Agent (`/etc/cosmo-nomad.d/cosmo-nomad.hcl`)

| Key | Value / meaning |
| --- | --- |
| `datacenter` / `name` | `cosmo` / `baremetal-jxyc-cosmo` |
| `data_dir` | `/data/nomad-cosmo` |
| `bind_addr` / `advertise` | `127.0.0.1` loopback only |
| `ports` | HTTP 5646, RPC 5647, Serf 5648 (TCP+UDP) |
| `server.bootstrap_expect` | 1 (single node server+client) |
| `client.servers` | `["127.0.0.1:5647"]` |
| `client.cni_path` | `/opt/cni/bin:/usr/lib/cni:/usr/libexec/cni` |
| `client.cni_config_dir` | `/etc/cosmo-nomad.d/cni` |
| `client.options["driver.allowlist"]` | `docker` only |
| `client.meta.cosmo_iceberg_rehome` | `"false"` by default; gate for `cosmo-iceberg` |
| `client.template.disable_file_sandbox` | `true`, so the NATS job template can `file` the 0600 token (and a future VM authkey template can read it) |
| `host_volume cosmo_src` | `/home/administrator/src/repos/Cosmo` rw |
| `host_volume cosmo_dev` | `/data/dev` ro |
| `host_volume cosmo_state` | `/home/administrator/.omega-host` rw |
| `host_volume cosmo_bridge` | `/home/administrator/.omega-bridge` ro (ledger password, provider token) |
| `plugin "docker"` | `allow_runtimes = ["kata-linux"]`, `allow_privileged = false`, `volumes.enabled = true`, `gc.image = false` |
| `acl.enabled` | `false` (loopback-only agent; see comment in the file) |

### Host files and Nomad variables (never in the repo)

| Item | Path / creation |
| --- | --- |
| Tailscale auth key (optional, VM node) | Not present by default and not required: no admin API/OAuth credential on this host to mint a per-VM key, so the VM runs `COSMO_TAILSCALE_REQUIRED=0` with no key template and no VM `tailscaled`. To give the VM its own node later, create `/home/administrator/.omega-host/vm/tailscale-authkey` mode 600, restore the Nomad template reading it into `local/tailscale-authkey` mounted at `/run/secrets`, and set `COSMO_TAILSCALE_REQUIRED=1` (tailscaled state lives at `/var/lib/tailscale`, so use a reusable/ephemeral key) |
| NATS token | `/home/administrator/.omega-host/nats/token` mode 600 (`openssl rand -hex 32`; template fails with path if absent) |
| Databend root password | `nomad var put nomad/jobs/cosmo-databend/credentials root_password=...` (same value as `~/.omega-bridge/databend-omega.pass` for migration) |
| Polaris bootstrap credentials | `nomad var put nomad/jobs/cosmo-iceberg/polaris-bootstrap credentials=...` |
| Iceberg Postgres password | `nomad var put nomad/jobs/cosmo-iceberg/pg-password password=...` |
| Iceberg S3 credentials | `nomad var put nomad/jobs/cosmo-iceberg/s3-credentials access_key=... secret_key=...` |
| Legacy ledger password | `~/.omega-bridge/databend-omega.pass` mode 600 (existing; read by `migrate-databend.sh`) |

Do not pass secrets on a shell line where it can be echoed or stored; write
them into a mode-600 file or use `nomad var put` from a protected terminal.
The repo contains no credentials.

### Job map and gates

| Job file | Job name | Notes / gate |
| --- | --- | --- |
| `jobs/databend.nomad.hcl` | `cosmo-databend` | one group `databend` with tasks `meta` (grpc 9191, raft 28004, admin 28002; advertises `localhost:9191`) and `query` (http 8000 static, `/health`) sharing the group netns; Nomad services `cosmo-databend-meta`/`cosmo-databend-query`; ungated (submission is the gate) |
| `jobs/nats.nomad.hcl` | `cosmo-nats` | group `nats`, image `nats:2.11-alpine`, ports 4222/8222, `/healthz`, poststart `streams` task; ungated |
| `jobs/iceberg.nomad.hcl` | `cosmo-iceberg` | groups `postgres` (postgres:16-alpine, DB `polaris`), `objectstore` (chrislusf/seaweedfs:latest S3 8333), `polaris` (apache/polaris:1.9.1, 8181, `POLARIS_BOOTSTRAP_CREDENTIALS` from template); gated `${meta.cosmo_iceberg_rehome} = true` |
| `jobs/cosmo.nomad.hcl` | `cosmo-host` | group `vm`: Kata runtime, CNI `cosmo-vm`, host volumes, `/health` on 4000, cpu 8000/mem 24000, update max_parallel 1/canary 0/auto_revert true; ungated |

## File map

| Source under `cosmo_host/deploy/nomad/` | Install / use |
| --- | --- |
| `preflight.sh` | run in place (read-only checks; exit 1 on any FAIL) |
| `agent/cosmo-nomad.service` | `/etc/systemd/system/cosmo-nomad.service` (0644) |
| `agent/cosmo-nomad.hcl` | `/etc/cosmo-nomad.d/cosmo-nomad.hcl` (0644) |
| `agent/cosmo-vm.conflist` | `/etc/cosmo-nomad.d/cni/cosmo-vm.conflist` (0644) |
| `vm/Dockerfile`, `vm/build.sh`, `vm/entrypoint.sh` | build `cosmo-kata-ubuntu:0.1` (context repo root + named context `release=...`); entrypoint copied into image |
| `net/apply.sh`, `net/revert.sh` | historical/unused: old `.196` macvlan link `cosmo-vm0` on `eno1` (kept for reference only; do not run) |
| `net/tailnet-only.nft`, `net/tailnet-only.sh` | run on host: `sudo cosmo_host/deploy/nomad/net/tailnet-only.sh` (nft tailnet-only ports + iptables FORWARD accepts for `cosmo-br0` egress); revert `sudo cosmo_host/deploy/nomad/net/tailnet-only-revert.sh` |
| `net/deny-inbound.nft` | optional inside the VM (tailscale0-in-VM design); must allow host gateway `10.99.0.1` on `eth0` if applied; not applied by default |
| `jobs/databend.nomad.hcl` | `nomad job run -address=http://127.0.0.1:5646 ...` |
| `jobs/nats.nomad.hcl` | same |
| `jobs/iceberg.nomad.hcl` | same, after flipping `meta.cosmo_iceberg_rehome` |
| `jobs/cosmo.nomad.hcl` | same, after image build and secrets/dirs are ready |
| `migrate-databend.sh` | run on host (default source `127.0.0.1:18000`, target `127.0.0.1:8000`) |

## Waves

### Wave 0 — Preflight and host preparation

```sh
cosmo_host/deploy/nomad/preflight.sh
```

Must exit 0 (WARN is allowed, but fix before the relevant wave). Expected base
PASS lines: kata binaries, kvm, nomad, ports 5646-5648, eno1 69.30.247.163/25,
default route via 69.30.247.129 dev eno1, tailscale 100.93.222.46, docker,
containerd. WARN checks: CNI plugins, docker `kata-linux` runtime, release
copy, `/data/nomad-cosmo/*` dirs, stray `.196` (retired public address),
host bridge `cosmo-br0`.

Install CNI reference plugins (`host-local`, `portmap`, `bridge`,
`loopback`) into `/opt/cni/bin` or `/usr/lib/cni` (for example
`sudo apt-get install -y containernetworking-plugins`; `cni_path` already
searches both). Create data directories:

```sh
sudo install -d -o 1000 -g 1000 -m 750 /data/nomad-cosmo /data/nomad-cosmo/nats
sudo install -d -m 755 /data/nomad-cosmo/databend/meta /data/nomad-cosmo/databend/data \
  /data/nomad-cosmo/objectstore
sudo install -d -o 70 -g 70 -m 700 /data/nomad-cosmo/iceberg/pg
```

### Wave 1 — Install the cosmo-nomad agent

The unit runs the agent as `root` (like `wanda-nomad`): bridge/CNI allocations
enter the Docker network namespace under `/var/run/docker/netns` (mode 0700
root), which the CNI `loopback` plugin cannot do as `administrator`.

```sh
sudo install -d -m 755 /etc/cosmo-nomad.d/cni
sudo install -m 644 cosmo_host/deploy/nomad/agent/cosmo-nomad.hcl /etc/cosmo-nomad.d/cosmo-nomad.hcl
sudo install -m 644 cosmo_host/deploy/nomad/agent/cosmo-vm.conflist /etc/cosmo-nomad.d/cni/cosmo-vm.conflist
sudo install -m 644 cosmo_host/deploy/nomad/agent/cosmo-nomad.service /etc/systemd/system/cosmo-nomad.service
sudo systemctl daemon-reload
sudo systemctl enable --now cosmo-nomad
```

Verification: `nomad config validate /etc/cosmo-nomad.d/cosmo-nomad.hcl` before install;
`systemctl is-active cosmo-nomad`; `nomad server members -address=http://127.0.0.1:5646`;
`nomad node status -address=http://127.0.0.1:5646` shows one `ready` node;
`nomad job validate -address=http://127.0.0.1:5646 <job file>` for each job.
Wanda's agent/ports remain untouched, with one config exception: because
`wanda-nomad` shares this Docker daemon, both agents disable the docker
driver's dangling-container reconciler (`plugin "docker" { config { gc {
dangling_containers { enabled = false } } } }` is in
`cosmo_host/deploy/nomad/agent/cosmo-nomad.hcl`; add the same block inside the
`gc` block of `/etc/nomad.d/wanda.hcl` and restart `wanda-nomad`). Otherwise
each agent's reconciler force-removes the other's running containers every
~10 minutes (exit 137; restarts then fail with a missing netns container).

Rollback: `sudo systemctl disable --now cosmo-nomad`, remove
`/etc/systemd/system/cosmo-nomad.service` and `/etc/cosmo-nomad.d/` (leave
`/data/nomad-cosmo` for later or remove after jobs are stopped).

### Wave 2 — Build the Kata Ubuntu image

```sh
cosmo_host/deploy/nomad/vm/build.sh
```

Requires `/data/opt/cosmo-host/current/cosmo_host` with `_build/prod` (run
`deploy/release.sh` first if missing). Prints the image id and tag
`cosmo-kata-ubuntu:0.1`. Verify runtime: `docker run --rm --runtime=kata-linux
--entrypoint /bin/true cosmo-kata-ubuntu:0.1`. Rollback: `docker rmi
cosmo-kata-ubuntu:0.1` once no allocation uses it.

### Wave 3 — Network (Tailscale-only, no public IP)

No public address is assigned to the host or VM. `net/apply.sh` (`.196`
macvlan `cosmo-vm0` on `eno1`) is retired and unused; keep it only for
history. The VM gets a private bridge address `10.99.0.10/24` on `cosmo-br0`
from the `cosmo-vm` CNI conflist, with NAT out of the host.

Bind the host endpoints to the tailnet and restrict them with nftables:

```sh
sudo nft -c -f cosmo_host/deploy/nomad/net/tailnet-only.nft   # syntax check
sudo cosmo_host/deploy/nomad/net/tailnet-only.sh
sudo nft list table inet cosmo_tailnet
sudo iptables -L FORWARD -v -n | head -4
```

The table `inet cosmo_tailnet` drops tcp dports `8000` and `14222` on any
interface other than `lo`, `tailscale0` and `cosmo-br0`; `tailnet-only.sh` also
installs the two iptables `FORWARD` accepts (`-i cosmo-br0` and established
returns) so the VM has egress through the host NAT. Rollback:
`sudo cosmo_host/deploy/nomad/net/tailnet-only-revert.sh`.

Publish the VM's HTTP surface through the host's tailnet identity:

```sh
sudo tailscale serve --bg --https=8444 http://10.99.0.10:4000
```

That serves `https://baremetal-jxyc.hedgehog-mooneye.ts.net:8444` (tailnet
only). `net/deny-inbound.nft` is optional now (designed for a tailscale0-in-VM
node) and is not applied by default; if used, it must allow the host gateway
`10.99.0.1` on `eth0`.

### Wave 4 — Storage and event-plane jobs

Create the host secret/variables from the table above first. Then:

```sh
nomad job run -address=http://127.0.0.1:5646 cosmo_host/deploy/nomad/jobs/databend.nomad.hcl
nomad job run -address=http://127.0.0.1:5646 cosmo_host/deploy/nomad/jobs/nats.nomad.hcl
```

Verify: `nomad job status -address=http://127.0.0.1:5646 cosmo-databend`;
`curl -fsS http://127.0.0.1:8000/health`; `nomad service info -address=http://127.0.0.1:5646 cosmo-databend-meta`;
`nomad alloc logs -address=http://127.0.0.1:5646 <alloc> streams` should
show both streams created; `nomad job status ... cosmo-nats` healthy.

`cosmo-iceberg` stays unplaced until operator approval: edit
`cosmo_iceberg_rehome = "true"` in `/etc/cosmo-nomad.d/cosmo-nomad.hcl`,
`sudo systemctl restart cosmo-nomad`, then `nomad job run .../iceberg.nomad.hcl`.
The existing continuum stack (`100.93.222.46:18181`) remains the archive until
then; rollback of a re-home is stopping `cosmo-iceberg` and flipping the meta
key back (old containers are untouched).

Rollback jobs: `nomad job stop -address=http://127.0.0.1:5646 <job>`; host
data dirs under `/data/nomad-cosmo` remain for inspection/retry.

### Wave 5 — Migrate the Databend ledger

```sh
cosmo_host/deploy/nomad/migrate-databend.sh --dry-run
cosmo_host/deploy/nomad/migrate-databend.sh            # or --force on a rerun
```

`--dry-run` reads only the source (`127.0.0.1:18000`, user `omega_prime`) and
prints `DRY RUN: <n> tables, <rows> rows in kanbanos_bridge` plus per-table
counts; no target writes. A real run creates the database/tables on the target
(`127.0.0.1:8000`, user `root`, same password file), inserts in batches, prints
`OK <table> rows=<n>` and `SUMMARY: ... all row counts match`, and exits
non-zero on any `MISMATCH` or pre-existing non-empty target table (unless
`--force`). Credentials stay in `~/.omega-bridge/databend-omega.pass` and are
never echoed.

Target auth (run once as root on the target before cutover): create role
`omega_plane` and user `omega_prime` (same password as the credential file) and
grant them `kanbanos_bridge`:

```sql
CREATE ROLE IF NOT EXISTS omega_plane;
GRANT ALL ON kanbanos_bridge.* TO ROLE omega_plane;
CREATE USER IF NOT EXISTS omega_prime IDENTIFIED BY '<password>' WITH DEFAULT_ROLE = 'omega_plane';
GRANT ROLE omega_plane TO USER omega_prime;
```

Cutover: add `OMEGA_DATABEND_URL=http://127.0.0.1:8000` to `~/.omega-host/env`
(`Continuum.Ledger` reads it), restart `cosmo-host`, and verify `/ready`
reports `"ledger":"ok"` (the check runs `SELECT 1` as `omega_prime` with role
`omega_plane`). Only then stop the legacy container if nothing else uses it:
`docker stop substrate-prod-databend` (reversible with `docker start
substrate-prod-databend`; do not remove it). Other estate services (e.g. the
reflex MCP server) may still connect to `127.0.0.1:18000`; if so, leave the
legacy container running — Cosmo is off it either way. Rollback: remove the
`OMEGA_DATABEND_URL` line, restart `cosmo-host`, and restore the legacy URL if
it was stopped.

### Wave 6 — Submit cosmo-host

Secrets/dirs: no Tailscale authkey is needed (`COSMO_TAILSCALE_REQUIRED=0`, no
authkey template; the VM runs no `tailscaled`). Confirm the cosmo-nomad node
has the `cosmo-vm` CNI network file installed and CNI plugins present, and that
host files `~/.omega-bridge` (`cosmo_bridge` host volume, mounted read-only)
and `~/.omega-host/nats/token` exist. The job env sets
`COSMO_VM_OMEGA_DATABEND_URL=http://100.93.222.46:8000`,
`COSMO_NATS_HOST=100.93.222.46`, `COSMO_NATS_PORT=14222`,
`OMEGA_NATS_TOKEN_PATH=/home/administrator/.omega-host/nats/token`,
`PHX_BIND=0.0.0.0`, and `COSMO_TAILSCALE_REQUIRED=0`.

Before the job can pass `/ready`, also:
- Apply `net/tailnet-only.nft` on the host (Wave 3) so tcp/8000 and tcp/14222
  are reachable only from `lo`, `tailscale0` and `cosmo-br0`.
- Rebuild `cosmo-kata-ubuntu:0.1` with `vm/build.sh` after a release change
  (base is Ubuntu 26.04 to match the host glibc 2.43 toolchain; the image
  mirrors `releases/<name>/cosmo_host` and copies repo-root `SOUL.md`).

Cutover from the host unit:

```sh
# 1. Point the nginx public vhost cosmo.swcstudio.space upstream at the VM bridge
#    (127.0.0.1:4000 -> 10.99.0.10:4000), reload nginx.
# 2. Stop and disable the host unit (so reboot cannot start two Cosmos on the
#    shared state) and run the Nomad job.
sudo systemctl stop cosmo-host.service
sudo systemctl disable cosmo-host.service
nomad job run -address=http://127.0.0.1:5646 cosmo_host/deploy/nomad/jobs/cosmo.nomad.hcl
# 3. Serve the VM over the tailnet (Wave 3).
sudo tailscale serve --bg --https=8444 http://10.99.0.10:4000
```

Verify: `nomad job status -address=http://127.0.0.1:5646 cosmo-host` running;
from the tailnet `curl -fsS
https://baremetal-jxyc.hedgehog-mooneye.ts.net:8444/health` and `/ready`;
`curl -sS http://10.99.0.10:4000/health` on the host (through `cosmo-br0` or
inside the VM) answers; host `127.0.0.1:4000` no longer serves after the
cutover. The Nomad HTTP service check is `/health` on port 4000 bound to
`PHX_BIND=0.0.0.0`.

Revert: restore the nginx upstream to `127.0.0.1:4000` and reload; point
`tailscale serve --bg --https=8444` back at `http://127.0.0.1:4000`;
`nomad job stop -address=http://127.0.0.1:5646 cosmo-host`; then
`sudo systemctl enable --now cosmo-host`.

Ship a new release to the VM (without starting the host unit):

```sh
COSMO_RELEASE_NO_RESTART=1 cosmo_host/deploy/release.sh main
cosmo_host/deploy/nomad/vm/build.sh
nomad job stop  -address=http://127.0.0.1:5646 cosmo-host
nomad job run -detach -address=http://127.0.0.1:5646 cosmo_host/deploy/nomad/jobs/cosmo.nomad.hcl
```

## Verification command summary

```sh
bash -n cosmo_host/deploy/nomad/preflight.sh
bash -n cosmo_host/deploy/nomad/vm/build.sh cosmo_host/deploy/nomad/vm/entrypoint.sh
bash -n cosmo_host/deploy/nomad/net/apply.sh cosmo_host/deploy/nomad/net/revert.sh
bash -n cosmo_host/deploy/nomad/migrate-databend.sh
shellcheck cosmo_host/deploy/nomad/preflight.sh cosmo_host/deploy/nomad/vm/build.sh \
  cosmo_host/deploy/nomad/vm/entrypoint.sh cosmo_host/deploy/nomad/net/apply.sh \
  cosmo_host/deploy/nomad/net/revert.sh cosmo_host/deploy/nomad/migrate-databend.sh
sudo nft -c -f cosmo_host/deploy/nomad/net/tailnet-only.nft
nomad config validate /etc/cosmo-nomad.d/cosmo-nomad.hcl
for f in cosmo_host/deploy/nomad/jobs/databend.nomad.hcl \
  cosmo_host/deploy/nomad/jobs/nats.nomad.hcl \
  cosmo_host/deploy/nomad/jobs/iceberg.nomad.hcl \
  cosmo_host/deploy/nomad/jobs/cosmo.nomad.hcl; do
  nomad job validate -address=http://127.0.0.1:5646 "$f"
done
```
