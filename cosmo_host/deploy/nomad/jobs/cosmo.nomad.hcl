# cosmo-host: Cosmo runs in a Nomad-scheduled Kata Ubuntu VM.
#
# Design choices (full contract in docs/deploy-nomad.md):
# - Kata Linux runtime ("kata-linux") gives the agent its own guest kernel.
# - The VM's network is the CNI network "cosmo-vm" (agent/cosmo-vm.conflist:
#   macvlan on eno1, static 69.30.247.196/25, gateway 69.30.247.129, DNS
#   1.1.1.1) selected by group network.mode = "cni/cosmo-vm"; the docker task
#   joins that netns automatically (no config.network_mode). Tailscale-first:
#   management/HTTP are reached via tailnet;
#   .196 is gated (net/apply.sh requires CONFIRM_PUBLIC_IP=1 and auto-reverts;
#   never keep the host cosmo-vm0 link while this CNI network owns .196).
# - Host volumes: cosmo_src (repo checkout, rw), cosmo_dev (/data/dev, ro),
#   cosmo_state (~/.omega-host, rw). The release copy is baked into the image
#   by vm/build.sh at /data/opt/cosmo-host/current/cosmo_host.
# - Event plane is NATS JetStream (no Kafka/brod). Cosmo's
#   existing Gnat config stays 127.0.0.1:4422 with token
#   ~/.omega-bridge/nats-plane.token for now; the dedicated future server is
#   job cosmo-nats. Pointing the VM at it is a runtime config change after
#   cutover, not configured here.
# - The Databend job cosmo-databend is the target after migrate-databend.sh;
#   the ledger's OMEGA_DATABEND_URL override is available if the operator sets
#   it later (for example to the host tailnet address). The legacy
#   substrate-prod-databend on 127.0.0.1:18000 is not touched by this job.
# - Tailscale auth key: a Nomad template reads the host file
#   /home/administrator/.omega-host/vm/tailscale-authkey with the template
#   `file` function (client.template.disable_file_sandbox = true in
#   cosmo-nomad.hcl), renders it into local/tailscale-authkey (mode 0600), and
#   the task's local/ dir is mounted at /run/secrets. A missing file makes the
#   template render fail in the allocation event naming the path, and
#   entrypoint.sh also requires it because COSMO_TAILSCALE_REQUIRED=1. There
#   is no Vault here; the key never appears in this file.
#
# Revert path:
#   nomad job stop -address=http://127.0.0.1:5646 cosmo-host
#   # optionally: docker stop cosmo-kata-ubuntu allocation container; the image
#   # can stay for retry. Bring the host systemd service back if needed:
#   #   sudo systemctl restart cosmo-host
#   # and remove the macvlan network address by stopping the job (Nomad CNI
#   # delete releases .196); run net/revert.sh if host cosmo-vm0 was applied.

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

    # Nomad service discovery registration for the VM; check /health on 4000.
    # Note: macvlan bridge mode can isolate the host parent (eno1) from the
    # child .196; if the host-side check flaps, verify /health from the tailnet
    # (`curl http://cosmo-vm:4000/health` or the VM tailscale IP) and use the
    # service only for discovery. Without check_restart a failed check does not
    # restart the task.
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
        # Bring lo up in the guest entrypoint (the cosmo-vm CNI conflist omits
        # the loopback plugin); the Kata container has no NET_ADMIN by default.
        capabilities {
          add = ["NET_ADMIN"]
        }
        # Do NOT set config.network_mode here: the group's
        # network.mode = "cni/cosmo-vm" makes Nomad create the CNI netns and
        # the docker driver joins it automatically. A Docker network_mode
        # value like "cosmo-vm" makes Docker look up a Docker network with
        # that name and fail with "network cosmo-vm not found".

        # The template below renders into local/tailscale-authkey; expose the
        # task local/ dir at /run/secrets so entrypoint.sh reads the same path.
        mount {
          type     = "bind"
          source   = "local"
          target   = "/run/secrets"
          readonly = true
        }
      }

      # File-source secret rendered by Nomad: {{ file ... }} reads the 0600
      # host key (sandbox opened for this loopback agent). Missing file =>
      # template render error naming the path; entrypoint.sh fails clearly if
      # COSMO_TAILSCALE_REQUIRED=1 and the key is empty.
      template {
        data = <<-EOF
{{ file "/home/administrator/.omega-host/vm/tailscale-authkey" | trimSpace }}
EOF
        destination = "local/tailscale-authkey"
        perms       = "0600"
        change_mode = "restart"
        splay       = "10s"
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
        MIX_ENV                    = "prod"
        # Bind all interfaces: the service check and tailnet reach the VM's
        # CNI/tailnet address, not its loopback (the host binds 127.0.0.1).
        PHX_BIND                   = "0.0.0.0"
        COSMO_TAILSCALE_REQUIRED   = "1"
        COSMO_TAILSCALE_AUTHKEY_FILE = "/run/secrets/tailscale-authkey"
        # Endpoint overrides for the VM once reachability is decided (operator
        # HITL): entries below override the host env file in entrypoint.sh.
        # COSMO_VM_OMEGA_DATABEND_URL = "http://<host-tailnet-ip>:8000"
        # COSMO_NATS_HOST = "<host-tailnet-ip>"
        # COSMO_NATS_PORT = "14222"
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
