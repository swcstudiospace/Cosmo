# cosmo-host: Cosmo runs in a Nomad-scheduled Kata Ubuntu VM.
#
# Design choices (full contract in docs/deploy-nomad.md):
# - Kata Linux runtime ("kata-linux") gives the agent its own guest kernel.
# - Tailscale-only, no public IP. The VM's network is the CNI network
#   "cosmo-vm" (agent/cosmo-vm.conflist: private bridge cosmo-br0, static
#   10.99.0.10/24, NAT, loopback, DNS 1.1.1.1) selected by group
#   network.mode = "cni/cosmo-vm"; the docker task joins that netns
#   automatically (no config.network_mode). Tailnet ingress is provided by
#   the host's existing tailnet identity:
#     tailscale serve --bg --https=8444 http://10.99.0.10:4000
#   so the VM is reachable at
#     https://baremetal-jxyc.hedgehog-mooneye.ts.net:8444
#   and never on the public NIC.
# - Host volumes: cosmo_src (repo checkout, rw), cosmo_dev (/data/dev, ro),
#   cosmo_state (~/.omega-host, rw), cosmo_bridge (~/.omega-bridge, ro:
#   ledger password + session provider token). The task also bind-mounts the
#   host's ~/.local/share/muse (ro: the chat's Muse conversation import reads
#   sessions here) and ~/.claude (ro: Claude Code projects the chat's Claude
#   import reads) at the same paths. The release copy is baked into the image
#   by vm/build.sh at /data/opt/cosmo-host/current/cosmo_host.
# - Event plane is NATS JetStream (no Kafka/brod). The VM uses the Nomad job
#   cosmo-nats, bound on the host tailnet address 100.93.222.46:14222 (its
#   client port is static 14222) and restricted to lo/tailscale0/cosmo-br0 by
#   net/tailnet-only.nft; the token is
#   /home/administrator/.omega-host/nats/token via OMEGA_NATS_TOKEN_PATH.
# - Ledger: OMEGA_DATABEND_URL is overridden to the Nomad cosmo-databend on
#   the host tailnet address 100.93.222.46:8000 (port 8000 is restricted the
#   same way). The legacy substrate-prod-databend on 127.0.0.1:18000 is not
#   touched by this job.
# - Tailscale node in the VM: optional. There is no admin API/OAuth credential
#   on this host to mint an auth key, so the job runs with
#   COSMO_TAILSCALE_REQUIRED=0 and no key template; entrypoint.sh still brings
#   tailscaled up when /run/secrets/tailscale-authkey is populated (restore a
#   template stanza reading /home/administrator/.omega-host/vm/tailscale-authkey
#   and set COSMO_TAILSCALE_REQUIRED=1 to join the VM as its own node).
#
# Revert path:
#   nomad job stop -address=http://127.0.0.1:5646 cosmo-host
#   # Bring the host systemd service back if needed:
#   #   sudo systemctl start cosmo-host
#   # Restore the tailnet serve route to the host if it was cut over:
#   #   sudo tailscale serve --bg --https=8444 http://127.0.0.1:4000

job "cosmo-host" {
  datacenters = ["cosmo"]
  namespace   = "default"
  type        = "service"

  update {
    # One allocation at a time; no canary. A failed update rolls back to the
    # previous job version automatically.
    max_parallel      = 1
    canary            = 0
    auto_revert       = true
    health_check      = "checks"
    min_healthy_time  = "30s"
    healthy_deadline  = "10m"
    progress_deadline = "15m"
  }

  group "vm" {
    count = 1

    # Host volumes (defined in /etc/cosmo-nomad.d/cosmo-nomad.hcl); mounted
    # into the task with volume_mount below.
    volume "src" {
      type      = "host"
      source    = "cosmo_src"
      read_only = false
    }
    volume "dev" {
      type      = "host"
      source    = "cosmo_dev"
      read_only = true
    }
    volume "state" {
      type      = "host"
      source    = "cosmo_state"
      read_only = false
    }
    volume "bridge" {
      type      = "host"
      source    = "cosmo_bridge"
      read_only = true
    }

    network {
      mode = "cni/cosmo-vm"
      port "http" {
        to = 4000
      }
    }

    # Nomad service discovery registration for the VM; check /health on 4000
    # at the private bridge address 10.99.0.10 (reachable from the host).
    service {
      name         = "cosmo-host"
      provider     = "nomad"
      port         = "http"
      address_mode = "alloc"
      tags         = ["cosmo", "phoenix"]

      check {
        type     = "http"
        path     = "/health"
        port     = "http"
        interval = "10s"
        timeout  = "5s"
      }
    }

    task "cosmo" {
      driver = "docker"

      config {
        image   = "cosmo-kata-ubuntu:0.1"
        runtime = "kata-linux"
        ports   = ["http"]
        # NET_ADMIN: the entrypoint brings lo up and configures the guest
        # eth0 with the CNI private address (Kata tcfilter leaves the guest
        # interface down; the address lives on the pause netns eth0).
        cap_add = ["NET_ADMIN"]
        # The chat importers resolve "~/.local/share/muse/sessions" and
        # "~/.claude/projects" (entrypoint sets HOME=/home/administrator).
        # Direct bind mounts (no host_volume registration needed): the VM
        # reads the host's Muse sessions and Claude Code projects read-only.
        mounts = [
          {
            type     = "bind"
            source   = "/home/administrator/.local/share/muse"
            target   = "/home/administrator/.local/share/muse"
            readonly = true
          },
          {
            type     = "bind"
            source   = "/home/administrator/.claude"
            target   = "/home/administrator/.claude"
            readonly = true
          },
          # Workspace repos listed in COSMO_AGENT_WORKSPACES: tool calls in the
          # VM edit the host checkout directly through these bind mounts.
          {
            type     = "bind"
            source   = "/home/administrator/src/repos/ClippyOS"
            target   = "/home/administrator/src/repos/ClippyOS"
            readonly = false
          },
          {
            type     = "bind"
            source   = "/home/administrator/src/repos/Portfolio"
            target   = "/home/administrator/src/repos/Portfolio"
            readonly = false
          },
          {
            type     = "bind"
            source   = "/home/administrator/src/repos/React-Framework"
            target   = "/home/administrator/src/repos/React-Framework"
            readonly = false
          },
          {
            type     = "bind"
            source   = "/home/administrator/src/repos/Wanda"
            target   = "/home/administrator/src/repos/Wanda"
            readonly = false
          },
        ]
        # Do NOT set config.network_mode here: the group's
        # network.mode = "cni/cosmo-vm" makes Nomad create the CNI netns and
        # the docker driver joins it automatically. A Docker network_mode
        # value like "cosmo-vm" makes Docker look up a Docker network with
        # that name and fail with "network cosmo-vm not found".

      }

      volume_mount {
        volume      = "src"
        destination = "/home/administrator/src/repos/Cosmo"
        read_only   = false
      }
      volume_mount {
        volume      = "dev"
        destination = "/data/dev"
        read_only   = true
      }
      volume_mount {
        volume      = "state"
        destination = "/home/administrator/.omega-host"
        read_only   = false
      }
      volume_mount {
        volume      = "bridge"
        destination = "/home/administrator/.omega-bridge"
        read_only   = true
      }

      env {
        MIX_ENV = "prod"
        # Bind all interfaces: the service check and tailnet proxy reach the
        # VM's private bridge address 10.99.0.10, not its loopback.
        PHX_BIND = "0.0.0.0"
        # No VM-local tailnet node (no admin credential on this host to mint an
        # auth key); ingress is the host's tailscale serve :8444.
        COSMO_TAILSCALE_REQUIRED = "0"
        # Host endpoints bound on the host tailnet address (net/tailnet-only.nft).
        COSMO_VM_OMEGA_DATABEND_URL = "http://100.93.222.46:8000"
        COSMO_NATS_HOST = "100.93.222.46"
        COSMO_NATS_PORT = "14222"
        OMEGA_NATS_TOKEN_PATH = "/home/administrator/.omega-host/nats/token"
        # Guest eth0 config matching agent/cosmo-vm.conflist (10.99.0.10/24).
        COSMO_VM_ADDR = "10.99.0.10/24"
        COSMO_VM_GATEWAY = "10.99.0.1"
        # Kata guest: no systemd-run user scope and no mounting a fresh /proc
        # in a userns; Jobs binds the guest /proc read-only instead.
        COSMO_JOB_JAIL_PROC_BIND = "1"
        # Model bridge: host grokbot-session-provider (loopback 18744) is
        # published on the host tailnet address via socat and nft-tailnet-only.
        GROKBOT_BRIDGE_URL = "http://100.93.222.46:18744"
        COSMO_AGENT_PROVIDER = "grokbot"
        # Muse session provider, direct (programme
        # cosmo-muse-direct-connection-2027-01-02): no MUSE_SPACE_URL, so
        # :agent_muse_session stays bound to CosmoHost.SessionProvider.
        # The provider surface on host loopback 18743 is published on the
        # host tailnet address by the direct-channel forwarder (W4 act,
        # pattern: cosmo-muse-space-proxy.service) and nft tailnet-only
        # must cover tcp/18743 before this env is deployed. The token
        # file is the read-only `bridge` volume mounted above.
        OMEGA_BRIDGE_URL = "http://100.93.222.46:18743"
        OMEGA_BRIDGE_TOKEN_PATH = "/home/administrator/.omega-bridge/bridge-token"
      }

      resources {
        cpu    = 8000
        memory = 24000
      }

      restart {
        attempts = 3
        interval = "10m"
        delay    = "10s"
        mode     = "delay"
      }

      logs {
        max_files     = 5
        max_file_size = 50
      }
    }
  }
}
