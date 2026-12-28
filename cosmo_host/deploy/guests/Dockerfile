# Origin: wanda
# The guest's image: a shell, Git, Python and cosmo-executor, which also holds the guest up.
# The build context is cosmo_host/native/cosmo_executor (deploy/guests/install.sh).
FROM rust@sha256:1906bb6dd3d6de828a5b0707f06fb35c1f1de4e79c3bceb0193df54e7caa6d32 AS executor
WORKDIR /src
COPY Cargo.toml Cargo.lock ./
COPY .cargo/ .cargo/
COPY src/ src/
RUN cargo build --release --locked --target x86_64-unknown-linux-musl

FROM alpine@sha256:49340b346798875b5592e5d420241f2f9cfba5f47e62ebb1446a1b34734e898f
# The work tree (/alloc/data) is the host's to own, so Git is told that it is the guest's to use.
# Held to a minor version (Node and npm to a major one), not to one build: Alpine's repositories drop a build
# once a newer one is out.
RUN apk add --no-cache git=~2.49 python3=~3.12 make=~4.4 gcc=~14.2 musl-dev=~1.2 nodejs=~22 npm=~11 \
 && git config --system --add safe.directory /alloc/data \
 && git config --system --add safe.directory '/alloc/data/*'
COPY --from=executor /src/target/x86_64-unknown-linux-musl/release/cosmo-executor /usr/local/bin/cosmo-executor
# Root is deliberate: the executor preserves file ownership while writing for the
# session, and the guest is a Kata VM with a read-only root and no capabilities.
USER root
