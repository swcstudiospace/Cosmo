# The Cosmo Nomad agent: a single server+client for the Kata Ubuntu VM stack,
# loopback-only and independent of the Wanda agent in /etc/nomad.d/wanda.hcl.
# Install to /etc/cosmo-nomad.d/cosmo-nomad.hcl (systemd unit cosmo-nomad.service).
# The CNI conflist for the VM network lives in /etc/cosmo-nomad.d/cni/.

datacenter = "cosmo"
name       = "baremetal-jxyc-cosmo"
data_dir   = "/data/nomad-cosmo"
bind_addr  = "127.0.0.1"

disable_update_check = true
log_level            = "INFO"

# 5646-5648 never collide with Wanda's 4646-4648. 5648 is TCP+UDP (Serf), so
# preflight checks both protocols.
ports {
  http = 5646
  rpc  = 5647
  serf = 5648
}

# Advertise loopback only: the agent is a single-host control plane and is never
# reached from the public network or the tailnet API directly.
advertise {
  http = "127.0.0.1"
  rpc  = "127.0.0.1"
  serf = "127.0.0.1"
}

server {
  enabled          = true
  bootstrap_expect = 1

  # A finished allocation's work tree is collected soon; it cannot be emptied
  # by the host once the guest is gone.
  job_gc_threshold = "10m"
}

client {
  enabled = true
  # Keep the alloc-mounts dir inside our own data tree (Nomad defaults it
  # next to /data, which is not writable by the agent user).
  alloc_mounts_dir = "/data/nomad-cosmo/alloc_mounts"
  servers = ["127.0.0.1:5647"]

  # Allocations use Nomad bridge or the cosmo-vm CNI network, not host
  # interfaces; loopback keeps the client fingerprint off the public NIC.
  network_interface = "lo"

  # CNI plugins and conflists. The conflist here defines network "cosmo-vm"
  # (macvlan on eno1, static 69.30.247.196/25, gateway 69.30.247.129).
  # CNI plugin search path mirrors Nomad's default; apt's
  # containernetworking-plugins installs into /usr/lib/cni.
  cni_path       = "/opt/cni/bin:/usr/lib/cni:/usr/libexec/cni"
  cni_config_dir = "/etc/cosmo-nomad.d/cni"

  # Only Docker (with the Kata runtime) may run here; no raw_exec/exec tasks.
  options {
    "driver.allowlist" = "docker"
  }

  # Node metadata gates jobs whose action needs operator approval. Both default
  # to false; the operator flips a key to "true" in this file, restarts
  # cosmo-nomad, then submits the job.
  #   cosmo_iceberg_rehome: job cosmo-iceberg (re-home of the continuum stack)
  meta {
    cosmo_iceberg_rehome = "false"
  }

  # The nats job template reads the 0600 token file
  # /home/administrator/.omega-host/nats/token with the template `file`
  # function; Nomad's default template sandbox only allows files under the
  # allocation directory, so the sandbox is opened for this trusted local agent
  # (the API is loopback-only). The token never appears in a job file.
  template {
    disable_file_sandbox = true
  }

  # Host volumes the cosmo-host job mounts into the Kata VM.
  host_volume "cosmo_src" {
    path      = "/home/administrator/src/repos/Cosmo"
    read_only = false
  }

  host_volume "cosmo_dev" {
    path      = "/data/dev"
    read_only = true
  }

  host_volume "cosmo_state" {
    path      = "/home/administrator/.omega-host"
    read_only = false
  }
  # Ledger password and NATS/session-provider tokens the VM reads from
  # ~/.omega-bridge (read-only; the VM never writes host secrets).
  host_volume "cosmo_bridge" {
    path      = "/home/administrator/.omega-bridge"
    read_only = true
  }
}

# The cosmo agent listens only on 127.0.0.1, is not exposed through the public
# NIC or tailnet, and runs alongside the operator's own user session on this
# dedicated host. ACLs are therefore off: there is no remote client to
# authenticate, and enabling them would require bootstrapping a management
# token for every local nomad command with no gain. Enable ACL + TLS later if
# this agent ever binds a non-loopback address.
acl {
  enabled = false
}

plugin "docker" {
  config {
    # Only the Kata Linux runtime may run containers: workloads get their own
    # guest kernel, never the host kernel.
    allow_runtimes   = ["kata-linux"]
    allow_privileged = false
    # Docker's default capability set plus net_admin, which the Kata VM
    # entrypoint uses to bring up lo and configure the guest eth0 with the
    # CNI-assigned private address (Kata tcfilter keeps the address on the
    # host-side pause interface; the guest interface starts down).
    allow_caps = [
      "audit_write", "chown", "dac_override", "fowner", "fsetid", "kill",
      "mknod", "net_admin", "net_bind_service", "net_raw", "setfcap",
      "setgid", "setpcap", "setuid", "sys_chroot",
    ]
    # Host bind mounts for job data directories (databend, iceberg, nats) and
    # the per-task `local` template mounts (cosmo-nats config).
    volumes {
      enabled = true
    }
    # Images are built locally (cosmo-kata-ubuntu:0.1) or pinned tags and must
    # not be garbage-collected by the client.
    gc {
      image     = false
      container = false
      # Wanda's Nomad agent shares this Docker daemon: each client's dangling
      # container reconciler treats the other agent's running containers as
      # untracked and force-removes them (exit 137). Disabled on both agents.
      dangling_containers {
        enabled = false
      }
    }
  }
}

ui {
  enabled = false
}
