# cosmo-nats: dedicated NATS JetStream server for Cosmo's event plane.
# NATS JetStream stays; no Kafka/brod.
# Do NOT touch the host's omega-plane-nats service or its ports
# (127.0.0.1:4222, tailnet 100.93.222.46:4422/8422); this job runs its own
# nats-server in a bridge network and stores JetStream under
# /data/nomad-cosmo/nats:/data.
# The Cosmo Kata VM reaches this server at the host tailnet address
# 100.93.222.46:14222 (client port published on host 14222, restricted to
# lo/tailscale0/cosmo-br0 by net/tailnet-only.nft) with token
# /home/administrator/.omega-host/nats/token (OMEGA_NATS_TOKEN_PATH in
# cosmo.nomad.hcl). The host's omega-plane-nats keeps 4222/4422/8422.
#
# Secrets: the 0600 file /home/administrator/.omega-host/nats/token (owned by
# administrator) is read at render time by the template `file` function
# (client.template.disable_file_sandbox = true in cosmo-nomad.hcl) and
# rendered into /etc/nats/nats-server.conf as authorization.token. If the file
# is missing, the template fails with the path in the allocation event and the
# task does not start. The same file is bind-mounted read-only at
# /run/secrets/nats-token for the one-shot streams task; Docker API mounts fail
# if the bind source is absent.
#
# Create the host directory and token before submitting:
#   sudo install -d -o 1000 -g 1000 -m 0750 /data/nomad-cosmo/nats
#   install -d -m 700 /home/administrator/.omega-host/nats
#   openssl rand -hex 32 > /home/administrator/.omega-host/nats/token
#   chmod 600 /home/administrator/.omega-host/nats/token

job "cosmo-nats" {
  datacenters = ["cosmo"]
  namespace   = "default"
  type        = "service"

  group "nats" {
    count = 1

    network {
      mode = "bridge"
      # Static host port 14222 (Tailscale-only via net/tailnet-only.nft); the
      # host's omega-plane-nats already owns 4222/4422.
      port "client" {
        static = 14222
        to     = 4222
      }
      port "monitor" {
        to = 8222
      }
    }

    service {
      name         = "cosmo-nats"
      provider     = "nomad"
      port         = "client"
      address_mode = "alloc"
      tags         = ["nats", "jetstream"]

      # Inside the shared group network namespace this is
      # http://127.0.0.1:8222/healthz.
      check {
        type     = "http"
        path     = "/healthz"
        port     = "monitor"
        interval = "10s"
        timeout  = "3s"
      }
    }

    service {
      name         = "cosmo-nats-monitor"
      provider     = "nomad"
      port         = "monitor"
      address_mode = "alloc"
      tags         = ["nats", "monitor"]
    }

    task "nats" {
      driver = "docker"

      config {
        # Pin the digest before production use; 2.11-alpine is the pinned
        # major/minor line. The official image entrypoint prepends nats-server
        # when the first arg is a flag, so args mirror the config path flag.
        image = "nats:2.11-alpine"
        args  = ["-c", "/etc/nats/nats-server.conf"]
        ports = ["client", "monitor"]

        # Template renders into local/nats-server.conf; mount local/ at
        # /etc/nats so the args path is the conventional one.
        mount {
          type     = "bind"
          source   = "local"
          target   = "/etc/nats"
          readonly = true
        }
        mount {
          type     = "bind"
          source   = "/data/nomad-cosmo/nats"
          target   = "/data"
          readonly = false
        }
      }

      template {
        data = <<-EOF
server_name: "cosmo-nats"
listen: 0.0.0.0:4222
http: 8222
authorization {
  token: {{ file "/home/administrator/.omega-host/nats/token" | trimSpace | toJSON }}
}
jetstream {
  store_dir: "/data/jetstream"
  max_memory_store: 1G
  max_file_store: 20G
}
EOF
        destination = "local/nats-server.conf"
        perms       = "0640"
        change_mode = "restart"
        splay       = "5s"
      }

      resources {
        cpu    = 2000
        memory = 2048
      }

      restart {
        attempts = 5
        interval = "10m"
        delay    = "5s"
        mode     = "delay"
      }
    }

    # One-shot poststart task: waits for nats to listen, then creates the
    # streams Cosmo needs. It runs in the same group network namespace, so
    # 127.0.0.1:4222 reaches nats (extra_hosts is ignored under Nomad's CNI
    # bridging), and ignores an already-existing stream so every restart is
    # idempotent.
    task "streams" {
      driver = "docker"

      lifecycle {
        hook = "poststart"
      }

      config {
        image      = "natsio/nats-box:latest"
        entrypoint = ["/bin/sh", "-c"]
        args = [<<-EOF
set -eu
token=$(tr -d '\r\n' < /run/secrets/nats-token)
url="nats://$token@127.0.0.1:4222"
i=0
until nats -s "$url" stream ls >/dev/null 2>&1; do
  i=$((i + 1))
  if [ "$i" -gt 60 ]; then
    echo "cosmo-nats: nats at 127.0.0.1:4222 not reachable after 120s" >&2
    exit 1
  fi
  sleep 2
done
add_stream() {
  if out=$(nats -s "$url" stream add "$@" 2>&1); then
    echo "cosmo-nats: stream ready: $1"
  elif printf '%s' "$out" | grep -qi 'already exists'; then
    echo "cosmo-nats: stream already exists: $1"
  else
    printf '%s\n' "$out" >&2
    return 1
  fi
}
add_stream CONTINUUM_MACHINES --subjects 'continuum.machine.*' --storage file --retention limits --max-msgs-per-subject=-1 --discard old --defaults
add_stream KANBANOS_BRIDGE --subjects 'kb.>' --storage file --defaults
EOF
        ]
        mount {
          type     = "bind"
          source   = "/home/administrator/.omega-host/nats/token"
          target   = "/run/secrets/nats-token"
          readonly = true
        }
      }

      resources {
        cpu    = 500
        memory = 256
      }

      restart {
        attempts = 3
        interval = "10m"
        delay    = "5s"
        mode     = "fail"
      }
    }
  }
}
