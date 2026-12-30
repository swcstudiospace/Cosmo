# Phase 245 — Nomad + Kata VM deployment of Cosmo (v28 start)

**Source:** operator request (Ultrathink plan session e33cd808-21fb-494e-bc52-a7feda3d8214, 8 nodes / 58 prompts, host:grok-bot). Spec: CHANGE_PROMPT with surfaces NOMAD_CLUSTER, DATABEND_SERVICE, ICEBERG_SERVICE, NATS_JETSTREAM_SERVICE, SOLANA_DEVNET_LEDGER, COSMO_KATA_VM, DEDICATED_SERVER_WORKSPACE, TOOL_STREAM_OBSERVABILITY.

## Goal
Run Cosmo as a Nomad-scheduled Kata Ubuntu VM with its own public IP (69.30.247.196/25, gw 69.30.247.129) and Tailscale, backed by Databend, Iceberg and a dedicated NATS JetStream job (`cosmo-nats`), with Solana devnet Merkle anchoring, all tool calls executing inside the VM while files are edited on the dedicated server, and live tool-output streams (redacted, replayable) for an application to display.

## Host facts (observed 2026-12-30, baremetal-jxyc)
- eno1 69.30.247.163/25 gw 69.30.247.129; tailscale0 100.93.222.46 (advertises exit routes, ip_forward off); nginx 80/443; Cosmo 127.0.0.1:4000 (prod unit, release /data/opt/cosmo-host/current, v27 65b7c526 live).
- Databend 127.0.0.1:18000 docker-proxy -> 172.16.0.3:8000 (cosmo ledger kanbanos_bridge, user omega_prime, password ~/.omega-bridge/databend-omega.pass); tailnet shim 100.93.222.46:18000.
- NATS omega-plane-nats 127.0.0.1:4422 (Cosmo's only Gnat user is lib/cosmo_host/continuum/flow.ex); tailnet shim :4422.
- Existing Nomad: wanda-nomad.service, dc wanda, 127.0.0.1:4646-4648, ACL+TLS, docker plugin allow_runtimes kata-asterinas/kata-linux, volumes disabled -> do not reuse.
- Kata installed: /opt/kata/bin/{kata-runtime,containerd-shim-kata-v2,qemu-system-x86_64}, /dev/kvm present.
- Iceberg stack already running: continuum-polaris (127.0.0.1:18181/18182), continuum-iceberg-pg (:25434), continuum-seaweedfs (:18333), iceberg-spike-minio (:19000/:19002); Redpanda substrate-prod-redpanda (:9092) is not used by Cosmo.
- Resources: 48 cores, 247G RAM (171G used), /data 594G free, load ~160.

## Decisions
- New dedicated `cosmo-nomad` agent (dc cosmo, ports 5646/5647/5648, own data_dir) — wanda-nomad untouched.
- VM runtime: Kata with kata-linux Linux guest running an Ubuntu 24.04 OCI image built from the release; docker driver volumes enabled; host volumes cosmo_src (rw), cosmo_dev (ro), cosmo_state (~/.omega-host rw); virtio-fs mounts.
- Network: Tailscale-only first; 69.30.247.196 assigned by a guarded macvlan on eno1 (ipvlan L2 fallback), enabling only with CONFIRM_PUBLIC_IP=1 and a 10-minute auto-revert; guest nftables default-deny inbound (lo, tailscale0, established); console stays on 127.0.0.1 inside the VM, reached over the tailnet.
- Event plane: NATS JetStream stays. A self-hosted `nats-server` with JetStream runs as Nomad job `cosmo-nats` (client `:4222`, monitor `:8222`, JetStream store `/data/nomad-cosmo/nats`, token file `/home/administrator/.omega-host/nats/token` mode 0600, streams `CONTINUUM_MACHINES` subjects `continuum.machine.*` and `KANBANOS_BRIDGE` subjects `kb.>`). Do not touch `omega-plane-nats.service` (`127.0.0.1:4422`) or Cosmo's existing Gnat path (config host `127.0.0.1` port `4422` token_path `~/.omega-bridge/nats-plane.token`); point Continuum.Flow host/port/token_path at the Nomad NATS service only if the operator repoints it. No Kafka/brod/WarpStream.
- Tool stream: new CosmoHost.Agent.ToolStream (chunk 16 KiB, 4 MiB per call, redact before broadcast/store, PubSub topics tool_stream:<session>:<call_id>, bounded replay buffer); disabled by default (COSMO_TOOL_STREAM=on).
- Solana: new CosmoHost.Anchor module — sha256 Merkle root per closed window, Memo tx ed25519 via :crypto, JSON-RPC devnet-only guard, retries on blockhash expiry, verify, idempotent; disabled by default until keypair is supplied (SOLANA_ANCHOR_KEYPAIR, SOLANA_RPC_URL, COSMO_ANCHOR=on).
- Data: migrate Databend (export/import + row-count compare, old container kept stopped); reuse existing Iceberg endpoints (Polaris/PG/SeaweedFS) with a cosmo warehouse until operator wants re-homing.

## Waves (from Ultralink synthesize branch: robust)
- Wave 0: preflight + contracts (deploy/nomad/preflight.sh, docs/deploy-nomad.md, config keys/deps).
- Wave 1 (parallel): Flow NATS/JetStream continuity; ToolStream; Anchor; cosmo-nomad + CNI; data jobs; VM image; network scripts; docs/runbook.
- Wave 2: cosmo VM job (tested Tailscale-only/private CNI first) + Databend migration script + router/controller stream endpoints when router.ex is free.
- Wave 3 (operator approval only, HITL cards ut-nomad-e33cd808): install/start cosmo-nomad, run data jobs, VM job Tailscale-only, Databend migration, public IP .196, Cosmo cutover, anchor enable.

## HITL defaults (cards filed)
1. Public IP delivery — default: Not routed yet; Tailscale first.
2. NATS JetStream — resolved by operator decision: dedicated `cosmo-nats` Nomad job; `omega-plane-nats` untouched; Cosmo keeps Gnat/JetStream.
3. HashiCorp scope — default: Nomad + Consul + Vault.
4. Data migration — default: Migrate Databend; reuse Iceberg.

## Verification
mix format --check-formatted; MIX_ENV=test mix compile --warnings-as-errors; mix test test/cosmo_host/continuum/flow_test.exs test/agent/tool_stream_test.exs test/cosmo_host/anchor_test.exs; nomad job validate each cosmo_host/deploy/nomad/jobs/*.nomad.hcl; docker build -f cosmo_host/deploy/nomad/vm/Dockerfile; bash -n + shellcheck on deploy/nomad scripts.

## Out of scope
Multi-server HA; moving other estate services off NATS; Solana mainnet; chat UI work (other session).
