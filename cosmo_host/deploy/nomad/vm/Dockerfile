# syntax=docker/dockerfile:1
# Cosmo Kata Ubuntu VM image. Built by vm/build.sh from the repository context
# with a named BuildKit context `release` pointing at the release copy
# /data/opt/cosmo-host/current/cosmo_host:
#
#   docker build \
#     --file cosmo_host/deploy/nomad/vm/Dockerfile \
#     --build-context release=/data/opt/cosmo-host/current/cosmo_host \
#     --tag cosmo-kata-ubuntu:0.1 \
#     /home/administrator/src/repos/Cosmo
#
# Runtime mounts (Nomad job cosmo-host, volumes from cosmo-nomad.hcl):
#   cosmo_src   /home/administrator/src/repos/Cosmo   rw
#   cosmo_dev   /data/dev                             ro (toolchain; mix/erlang live here)
#   cosmo_state /home/administrator/.omega-host       rw (env, journal, tokens)
# /data/opt/cosmo-host/current/cosmo_host is copied into the image at build
# time from the named `release` context, so the VM runs the same prod build
# that deploy/release.sh published.

FROM ubuntu:26.04

ENV DEBIAN_FRONTEND=noninteractive \
    LANG=C.UTF-8 \
    TZ=UTC

# Base tools: curl/ca-certificates for the Tailscale repo, git for the checkout,
# nftables for deny-inbound.nft, iproute2/iputils-ping for diagnostics,
# util-linux for mountpoint/setpriv, procps for ps/pgrep.
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      bubblewrap \
      ca-certificates \
      curl \
      git \
      iproute2 \
      iputils-ping \
      nftables \
      openssl \
      procps \
      util-linux \
 && rm -rf /var/lib/apt/lists/*

# Tailscale from its official Ubuntu noble repository (noble packages run on
# 26.04; the noble codename is what the Tailscale repo publishes).
RUN install -d -m 0755 /usr/share/keyrings \
 && curl -fsSL https://pkgs.tailscale.com/stable/ubuntu/noble.noarmor.gpg \
      -o /usr/share/keyrings/tailscale-archive-keyring.gpg \
 && curl -fsSL https://pkgs.tailscale.com/stable/ubuntu/noble.tailscale-keyring.list \
      -o /etc/apt/sources.list.d/tailscale.list \
 && apt-get update \
 && apt-get install -y --no-install-recommends tailscale \
 && rm -rf /var/lib/apt/lists/*

# User administrator uid/gid 1000, matching the host user that owns the mounts.
# The base image ships user/group ubuntu at uid/gid 1000; rename it so the
# mounted checkout and state stay writable by the agent user. The base must
# match the host's glibc (26.04 / glibc 2.43) because /data/dev's Erlang/Elixir
# toolchain is bind-mounted into the VM.
RUN if id ubuntu >/dev/null 2>&1; then \
      groupmod -n administrator ubuntu \
      && usermod -l administrator -d /home/administrator -m -s /bin/bash ubuntu; \
    elif ! id administrator >/dev/null 2>&1; then \
      groupadd -g 1000 administrator \
      && useradd -m -u 1000 -g 1000 -s /bin/bash administrator; \
    fi \
 && test "$(id -u administrator)" = 1000 \
 && test "$(id -g administrator)" = 1000

# Copy the release copy (prod build, deps, native ports) to the same layout it
# occupies on the host: /data/opt/cosmo-host/releases/<name>/cosmo_host with
# current -> releases/<name>. Mix's compile manifest records absolute source
# paths of the release build, so the release directory name MUST match the
# host release (build.sh passes it as RELEASE_NAME); otherwise Mix recompiles
# the whole app at boot. Repo-root SOUL.md is read at compile time
# (lib/cosmo_host/soul.ex) and must sit beside cosmo_host/ in the release.
ARG RELEASE_NAME=release
RUN --mount=type=bind,from=release,source=.,target=/mnt/release \
    mkdir -p /data/opt/cosmo-host/releases/${RELEASE_NAME}/cosmo_host \
 && cp -a /mnt/release/. /data/opt/cosmo-host/releases/${RELEASE_NAME}/cosmo_host/ \
 && chown -R 1000:1000 /data/opt/cosmo-host/releases/${RELEASE_NAME} \
 && test -f /data/opt/cosmo-host/releases/${RELEASE_NAME}/cosmo_host/mix.exs \
 && test -d /data/opt/cosmo-host/releases/${RELEASE_NAME}/cosmo_host/_build/prod \
 && ln -sfn /data/opt/cosmo-host/releases/${RELEASE_NAME} /data/opt/cosmo-host/current
COPY SOUL.md /data/opt/cosmo-host/releases/${RELEASE_NAME}/SOUL.md
RUN chown 1000:1000 /data/opt/cosmo-host/releases/${RELEASE_NAME}/SOUL.md

RUN install -d -m 0755 /var/lib/tailscale /run/tailscale /run/secrets /var/log
COPY cosmo_host/deploy/nomad/vm/entrypoint.sh /usr/local/bin/entrypoint.sh
RUN chmod 0755 /usr/local/bin/entrypoint.sh

WORKDIR /data/opt/cosmo-host/current/cosmo_host
EXPOSE 4000
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
