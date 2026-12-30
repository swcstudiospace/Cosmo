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
- **Tailscale-first, `.196` is a gated macvlan address.**
  Administration and Cosmo's HTTP surface are reached over the tailnet (host
  `100.93.222.46`, VM node `cosmo-vm`). The public address `69.30.247.196/25`
  is only assigned by the CNI network `cosmo-vm` (macvlan on `eno1` mode
  bridge, static host-local IPAM, gateway `.129`, DNS `1.1.1.1`, no `::/0`).
  For manual testing, `net/apply.sh` creates a host macvlan link `cosmo-vm0`
  only with `CONFIRM_PUBLIC_IP=1`, records the eno1 baseline, and schedules an
  auto-revert unit (`cosmo-net-revert-<epoch>`, 600 s default;
  `AUTO_REVERT_SECONDS=0` keeps it until `net/revert.sh`). **Never run the host
  `cosmo-vm0` link and the Nomad CNI `cosmo-vm` network at the same time** —
  they claim the same `.196`. Inside the VM,
  `net/deny-inbound.nft` drops all inbound except loopback, `tailscale0`,
  established/related, rate-limited ICMP/ICMPv6 and Tailscale UDP 41641.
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
  `127.0.0.1:4222`, tailnet `100.93.222.46:4422` and `:8422`. Cosmo's existing
  Gnat path is kept: `Continuum.Flow` `127.0.0.1:4422` with token
  `~/.omega-bridge/nats-plane.token` for now; pointing the VM at `cosmo-nats`
  is a later runtime configuration change.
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
  when the authkey secret exists, then drops to `administrator` (uid 1000) and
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
| `client.template.disable_file_sandbox` | `true`, so the NATS job template can `file` the 0600 token |
| `host_volume cosmo_src` | `/home/administrator/src/repos/Cosmo` rw |
| `host_volume cosmo_dev` | `/data/dev` ro |
| `host_volume cosmo_state` | `/home/administrator/.omega-host` rw |
| `plugin "docker"` | `allow_runtimes = ["kata-linux"]`, `allow_privileged = false`, `volumes.enabled = true`, `gc.image = false` |
| `acl.enabled` | `false` (loopback-only agent; see comment in the file) |

### Host files and Nomad variables (never in the repo)

| Item | Path / creation |
| --- | --- |
| Tailscale auth key | `/home/administrator/.omega-host/vm/tailscale-authkey` mode 600 (Nomad template `file` source renders it into `local/tailscale-authkey`, mounted at `/run/secrets`; allocation template fails naming the path if absent; tailscaled state lives at `/var/lib/tailscale` in the VM container, so use a reusable/ephemeral key) |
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
| `net/apply.sh`, `net/revert.sh` | run on host (mode 755); schedule/remove host `cosmo-vm0` |
| `net/deny-inbound.nft` | copy/apply inside the VM: `sudo nft -f deny-inbound.nft` |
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
copy, `/data/nomad-cosmo/*` dirs, stray `.196`/`cosmo-vm0`.

Install CNI reference plugins (`macvlan`, `host-local`, `portmap`, `bridge`,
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

### Wave 3 — Network (gated, reversible)

Do **not** run this together with the `cosmo-host` CNI allocation.

```sh
CONFIRM_PUBLIC_IP=1 cosmo_host/deploy/nomad/net/apply.sh   # auto-reverts in 600 s
# manual keep for longer: AUTO_REVERT_SECONDS=0 .../net/apply.sh
cosmo_host/deploy/nomad/net/revert.sh                      # or let the unit fire
```

`apply.sh` refuses unless `CONFIRM_PUBLIC_IP=1`, eno1 is `69.30.247.163/25`,
the default route is via `69.30.247.129 dev eno1`, and `.196` is not on another
interface. It records `/run/cosmo-net-baseline.txt` and the auto-revert unit
name in `/run/cosmo-net-revert.unit`. The link is runtime-only (gone after
reboot); re-run apply.sh if needed. Rollback: `net/revert.sh` (idempotent;
deletes `cosmo-vm0` and verifies eno1 against the baseline).

When the VM runs, install the firewall inside it:
`sudo nft -f net/deny-inbound.nft`; rollback `sudo nft delete table inet
cosmo_vm`.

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

Secrets/dirs: `/home/administrator/.omega-host/vm/tailscale-authkey` mode 600;
ensure no host `cosmo-vm0` (`net/revert.sh` if apply.sh was used); confirm the
cosmo-nomad node has the `cosmo-vm` CNI network file installed and CNI plugins
present. Add the VM to the tailnet with hostname `cosmo-vm` via the key file.

Before the job can pass `/ready`, also:
- Confirm the provider routes `69.30.247.196` to this host (the conflist pins
  it as the VM CNI address; without routing it is an unconfirmed ARP claim).
- The VM reads host secrets from `~/.omega-bridge` (`cosmo_bridge` host volume,
  mounted read-only) and needs `capabilities { add = ["NET_ADMIN"] }` so the
  entrypoint can bring `lo` up (the conflist omits the loopback plugin).
- `PHX_BIND=0.0.0.0` is set in the job so the service check/tailnet reach the
  VM address; the host env file's loopback endpoints are not reachable inside
  the VM. Decide how the VM reaches Databend and NATS (bind them on the host's
  tailnet address, run them inside the VM, or expose on the LAN), then set
  `COSMO_VM_OMEGA_DATABEND_URL`, `COSMO_NATS_HOST` and `COSMO_NATS_PORT` in the
  job env (`COSMO_NATS_*` are read by config/runtime.exs).
- Rebuild `cosmo-kata-ubuntu:0.1` with `vm/build.sh` after a release change
  (base is Ubuntu 26.04 to match the host glibc 2.43 toolchain; the image
  mirrors `releases/<name>/cosmo_host` and copies repo-root `SOUL.md`).

```sh
nomad job run -address=http://127.0.0.1:5646 cosmo_host/deploy/nomad/jobs/cosmo.nomad.hcl
```

Verify: `nomad job status -address=http://127.0.0.1:5646 cosmo-host` running;
`nomad alloc logs -stderr -address=http://127.0.0.1:5646 <alloc> cosmo` shows
tailscale up and Phoenix boot; from the tailnet `curl -fsS
http://cosmo-vm:4000/health` and `/ready`; inside the VM (`tailscale ssh` or
console) `nft list table inet cosmo_vm` after applying `deny-inbound.nft`.
The Nomad HTTP service check is `/health` on port 4000; macvlan parent/child
isolation can make a host-side check flap — verify over tailnet and do not add
`check_restart` until that is proven.

Rollback: `nomad job stop -address=http://127.0.0.1:5646 cosmo-host`
(stops the Kata VM and removes the Nomad CNI address); if the host systemd
service was disabled for the move, `sudo systemctl restart cosmo-host` brings
the release path back; `net/revert.sh` cleans up any host macvlan link.

## Verification command summary

```sh
bash -n cosmo_host/deploy/nomad/preflight.sh
bash -n cosmo_host/deploy/nomad/vm/build.sh cosmo_host/deploy/nomad/vm/entrypoint.sh
bash -n cosmo_host/deploy/nomad/net/apply.sh cosmo_host/deploy/nomad/net/revert.sh
bash -n cosmo_host/deploy/nomad/migrate-databend.sh
shellcheck cosmo_host/deploy/nomad/preflight.sh cosmo_host/deploy/nomad/vm/build.sh \
  cosmo_host/deploy/nomad/vm/entrypoint.sh cosmo_host/deploy/nomad/net/apply.sh \
  cosmo_host/deploy/nomad/net/revert.sh cosmo_host/deploy/nomad/migrate-databend.sh
nomad config validate /etc/cosmo-nomad.d/cosmo-nomad.hcl
for f in cosmo_host/deploy/nomad/jobs/databend.nomad.hcl \
  cosmo_host/deploy/nomad/jobs/nats.nomad.hcl \
  cosmo_host/deploy/nomad/jobs/iceberg.nomad.hcl \
  cosmo_host/deploy/nomad/jobs/cosmo.nomad.hcl; do
  nomad job validate -address=http://127.0.0.1:5646 "$f"
done
```
