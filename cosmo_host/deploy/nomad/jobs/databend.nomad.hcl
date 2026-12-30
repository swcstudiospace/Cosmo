# cosmo-databend: a Nomad-local Databend (meta + query) for the Cosmo ledger.
# Replaces the legacy substrate-prod-databend container (http://127.0.0.1:18000)
# only after migrate-databend.sh has copied kanbanos_bridge and the counts
# match; the legacy container is left stopped (docker stop, not removed) for
# rollback. Do not run this job until /data/nomad-cosmo/databend/{meta,data}
# exist on the host (preflight WARNs if missing).
#
# Query HTTP is published on host port 8000 (the legacy instance keeps 18000
# until cutover). Both tasks are root in their images; host bind directories
# are created root-owned by the install steps.
#
# Secrets: QUERY_DEFAULT_PASSWORD comes from Nomad variable
#   nomad var put nomad/jobs/cosmo-databend/credentials root_password=...
# (same value as ~/.omega-bridge/databend-omega.pass for the migration run).
# The variable is rendered into the query env template; no credential is in
# this file.

job "cosmo-databend" {
  datacenters = ["cosmo"]
  namespace   = "default"
  type        = "service"

  group "meta" {
    count = 1

    network {
      mode = "bridge"
      port "grpc" {
        to = 9191
      }
      port "raft" {
        to = 28004
      }
      port "admin" {
        to = 28002
      }
    }

    service {
      name         = "cosmo-databend-meta"
      provider     = "nomad"
      port         = "grpc"
      address_mode = "alloc"
      tags         = ["databend", "meta", "grpc"]

      check {
        type     = "tcp"
        interval = "10s"
        timeout  = "3s"
      }
    }

    task "meta" {
      driver = "docker"

      config {
        # Pin the digest before relying on this for anything beyond the first
        # migration: datafuselabs/databend-meta:latest moves nightly.
        image = "datafuselabs/databend-meta:latest"
        ports = ["grpc", "raft", "admin"]

        # databend-meta 1.2.956+ removed METASRV_* environment configuration;
        # the explicit config file below is the supported way to set single
        # node mode and the /data raft/log locations.
        args = ["-c", "/etc/databend/databend-meta.toml"]

        # Templates are rendered into the task's local/ dir (Nomad docker
        # restriction); mount it at /etc/databend so args can use the stable path.
        mount {
          type     = "bind"
          source   = "local"
          target   = "/etc/databend"
          readonly = true
        }
        mount {
          type     = "bind"
          source   = "/data/nomad-cosmo/databend/meta"
          target   = "/data"
          readonly = false
        }
      }

      template {
        data = <<-EOF
admin_api_address = "0.0.0.0:28002"
grpc_api_address = "0.0.0.0:9191"
grpc_api_advertise_host = "localhost"

[log.file]
level = "INFO"
format = "text"
dir = "/data/logs"

[raft_config]
id = 0
raft_dir = "/data/raft"
raft_api_port = 28004
raft_listen_host = "0.0.0.0"
raft_advertise_host = "localhost"
single = true
EOF
        destination = "local/databend-meta.toml"
        change_mode = "restart"
        perms       = "0644"
      }

      resources {
        cpu    = 2000
        memory = 4096
      }

      restart {
        attempts = 5
        interval = "10m"
        delay    = "5s"
        mode     = "delay"
      }
    }
  }

  group "query" {
    count = 1

    network {
      mode = "bridge"
      # Static host port 8000 for migrate-databend.sh and local operator use;
      # 18000 belongs to substrate-prod-databend until cutover.
      port "http" {
        static = 8000
        to     = 8000
      }
    }

    service {
      name         = "cosmo-databend-query"
      provider     = "nomad"
      port         = "http"
      address_mode = "alloc"
      tags         = ["databend", "query", "http"]

      check {
        type     = "http"
        path     = "/v1/health"
        interval = "10s"
        timeout  = "3s"
      }
    }

    task "query" {
      driver = "docker"

      config {
        # Pin the digest before production use; latest tracks nightly builds.
        image = "datafuselabs/databend-query:latest"
        ports = ["http"]
        # databend-query takes its config with -c (same as the CI sample
        # script `databend-query -c databend_query_config_spec.toml`).
        args = ["-c", "/etc/databend/databend-query.toml"]
        mount {
          type     = "bind"
          source   = "local"
          target   = "/etc/databend"
          readonly = true
        }
        mount {
          type     = "bind"
          source   = "/data/nomad-cosmo/databend/data"
          target   = "/data"
          readonly = false
        }
      }

      # The query config is rendered by Nomad: [meta] endpoints is the
      # equivalent of QUERY_META_ADDRS = "meta:9191" resolved through Nomad
      # service discovery (the meta group is another allocation on the Nomad
      # bridge); storage is local fs under /data; the root user's password is
      # the Nomad variable written as a sha256 hash (sha256Hex), never
      # plaintext. The template waits for the meta service and the variable.
      template {
        data = <<-EOF
[query]
http_handler_host = "0.0.0.0"
http_handler_port = 8000
mysql_handler_host = "0.0.0.0"
mysql_handler_port = 3306
flight_api_address = "0.0.0.0:9090"
admin_api_address = "0.0.0.0:8080"
metric_api_address = "0.0.0.0:7070"
tenant_id = "default"
cluster_id = "default"

[[query.users]]
name = "root"
auth_type = "sha256_password"
auth_string = "{{ with nomadVar "nomad/jobs/cosmo-databend/credentials" }}{{ .root_password | sha256Hex }}{{ end }}"

[log]
[log.file]
level = "INFO"
format = "text"
dir = "/data/logs"

[meta]
endpoints = ["{{ range nomadService "cosmo-databend-meta" }}{{ .Address }}:{{ .Port }}{{ end }}"]
username = "root"
password = "root"
client_timeout_in_second = 60
auto_sync_interval = 60

[storage]
type = "fs"
[storage.fs]
data_path = "/data"
EOF
        destination = "local/databend-query.toml"
        change_mode = "restart"
        perms       = "0600"
      }

      resources {
        cpu    = 2000
        memory = 4096
      }

      restart {
        attempts = 5
        interval = "10m"
        delay    = "5s"
        mode     = "delay"
      }
    }
  }
}
