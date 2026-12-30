# NOTE: default reuses the existing continuum stack over tailnet 100.93.222.46:18181 until operator approves re-home
#
# cosmo-iceberg: Polaris catalog + Postgres + SeaweedFS object store as a
# Nomad job. This re-homes the existing continuum stack (continuum-polaris,
# continuum-iceberg-pg, continuum-seaweedfs under /data/continuum) into
# Nomad. It is gated on node meta cosmo_iceberg_rehome = "true" (default
# "false" in /etc/cosmo-nomad.d/cosmo-nomad.hcl): until the operator flips
# that key and restarts cosmo-nomad, this job cannot be placed and the
# existing continuum stack remains the archive. Keeping the old stack
# running is the rollback path; do not stop its containers in the same wave.
#
# Secrets (Nomad variables, never in this file; templates render env):
#   nomad var put nomad/jobs/cosmo-iceberg/polaris-bootstrap credentials=...
#   nomad var put nomad/jobs/cosmo-iceberg/pg-password password=...
#   nomad var put nomad/jobs/cosmo-iceberg/s3-credentials access_key=... secret_key=...
# If a variable is missing the template does not render and the allocation
# event reports the missing Nomad variable path.
#
# Host directories (create before submitting; iceberg/pg needs postgres uid 70):
#   sudo install -d -o 70 -g 70 -m 700 /data/nomad-cosmo/iceberg/pg
#   sudo install -d -m 755 /data/nomad-cosmo/objectstore
#
# Services are resolved with Nomad service discovery (alloc IPs on the Nomad
# bridge); the three groups start independently, so Polaris restarts until
# Postgres/SeaweedFS answer (restart attempts 5) and the streams are idempotent.

job "cosmo-iceberg" {
  datacenters = ["cosmo"]
  namespace   = "default"
  type        = "service"

  # Operator gate: the existing continuum stack is the default archive until
  # the re-home is approved. Flip in cosmo-nomad.hcl meta block.
  constraint {
    attribute = "${meta.cosmo_iceberg_rehome}"
    operator  = "="
    value     = "true"
  }

  group "postgres" {
    count = 1

    network {
      mode = "bridge"
      port "postgres" {
        to = 5432
      }
    }

    service {
      name         = "cosmo-iceberg-postgres"
      provider     = "nomad"
      port         = "postgres"
      address_mode = "alloc"
      tags         = ["iceberg", "postgres"]

      check {
        type     = "tcp"
        interval = "10s"
        timeout  = "3s"
      }
    }

    task "postgres" {
      driver = "docker"

      config {
        image = "postgres:16-alpine"
        ports = ["postgres"]
        mount {
          type     = "bind"
          source   = "/data/nomad-cosmo/iceberg/pg"
          target   = "/var/lib/postgresql/data"
          readonly = false
        }
      }

      env {
        POSTGRES_DB   = "polaris"
        POSTGRES_USER = "postgres"
      }

      template {
        data = <<-EOF
POSTGRES_PASSWORD={{ with nomadVar "nomad/jobs/cosmo-iceberg/pg-password" }}{{ .password }}{{ end }}
EOF
        destination = "secrets/pg.env"
        env         = true
        change_mode = "restart"
        perms       = "0600"
      }

      resources {
        cpu    = 1000
        memory = 2048
      }

      restart {
        attempts = 5
        interval = "10m"
        delay    = "5s"
        mode     = "delay"
      }
    }
  }

  group "objectstore" {
    count = 1

    network {
      mode = "bridge"
      port "s3" {
        to = 8333
      }
      port "master" {
        to = 9333
      }
      port "volume" {
        to = 8080
      }
      port "filer" {
        to = 8888
      }
    }

    service {
      name         = "cosmo-iceberg-objectstore"
      provider     = "nomad"
      port         = "s3"
      address_mode = "alloc"
      tags         = ["iceberg", "s3", "seaweedfs"]

      check {
        type     = "tcp"
        interval = "10s"
        timeout  = "3s"
      }
    }

    task "seaweedfs" {
      driver = "docker"

      config {
        # Pin the digest before the archive depends on it; latest tracks
        # chrislusf/seaweedfs releases.
        image = "chrislusf/seaweedfs:latest"
        args = [
          "server",
          "-s3",
          "-s3.port=8333",
          "-dir=/data",
          "-master.port=9333",
          "-volume.port=8080",
          "-filer.port=8888"
        ]
        ports = ["s3", "master", "volume", "filer"]
        mount {
          type     = "bind"
          source   = "/data/nomad-cosmo/objectstore"
          target   = "/data"
          readonly = false
        }
      }

      resources {
        cpu    = 1000
        memory = 1024
      }

      restart {
        attempts = 5
        interval = "10m"
        delay    = "5s"
        mode     = "delay"
      }
    }
  }

  group "polaris" {
    count = 1

    network {
      mode = "bridge"
      port "http" {
        to = 8181
      }
    }

    service {
      name         = "cosmo-iceberg-polaris"
      provider     = "nomad"
      port         = "http"
      address_mode = "alloc"
      tags         = ["iceberg", "polaris", "catalog"]

      check {
        type     = "tcp"
        interval = "10s"
        timeout  = "3s"
      }
    }

    task "polaris" {
      driver = "docker"

      config {
        image = "apache/polaris:1.9.1"
        ports = ["http"]
      }

      env {
        POLARIS_PERSISTENCE_TYPE  = "relational-jdbc"
        QUARKUS_DATASOURCE_USERNAME = "postgres"
        AWS_REGION                = "us-east-1"
        AWS_EC2_METADATA_DISABLED = "true"
      }

      # Env rendered from Nomad variables and Nomad service discovery:
      # - POLARIS_BOOTSTRAP_CREDENTIALS from the secret variable (never in repo)
      # - Postgres JDBC URL and SeaweedFS S3/STS endpoints use the other groups'
      #   Nomad-service alloc addresses; the template waits for those services.
      template {
        data = <<-EOF
POLARIS_BOOTSTRAP_CREDENTIALS={{ with nomadVar "nomad/jobs/cosmo-iceberg/polaris-bootstrap" }}{{ .credentials }}{{ end }}
QUARKUS_DATASOURCE_PASSWORD={{ with nomadVar "nomad/jobs/cosmo-iceberg/pg-password" }}{{ .password }}{{ end }}
QUARKUS_DATASOURCE_JDBC_URL=jdbc:postgresql://{{ range nomadService "cosmo-iceberg-postgres" }}{{ .Address }}:{{ .Port }}{{ end }}/polaris?currentSchema=public
AWS_ENDPOINT_URL_S3=http://{{ range nomadService "cosmo-iceberg-objectstore" }}{{ .Address }}:{{ .Port }}{{ end }}
AWS_ENDPOINT_URL_STS=http://{{ range nomadService "cosmo-iceberg-objectstore" }}{{ .Address }}:{{ .Port }}{{ end }}
AWS_ACCESS_KEY_ID={{ with nomadVar "nomad/jobs/cosmo-iceberg/s3-credentials" }}{{ .access_key }}{{ end }}
AWS_SECRET_ACCESS_KEY={{ with nomadVar "nomad/jobs/cosmo-iceberg/s3-credentials" }}{{ .secret_key }}{{ end }}
EOF
        destination = "secrets/polaris.env"
        env         = true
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
        delay    = "10s"
        mode     = "delay"
      }
    }
  }
}
