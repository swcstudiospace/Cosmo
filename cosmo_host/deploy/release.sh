#!/usr/bin/env bash
# Build a release copy of Cosmo under /data/opt/cosmo-host, point cosmo-host at it, restart, and roll back if it
# does not answer /health or its agent engine is down (/ready). The copy is cloned from the project folder on this host, not from GitHub. Only
# committed history is copied, so uncommitted edits there cannot reach the live host.
# Usage: deploy/release.sh [ref]   (default: the folder's main)
set -euo pipefail

root=${COSMO_HOST_ROOT:-/data/opt/cosmo-host}
source_dir=${COSMO_HOST_SOURCE:-/data/administrator/src/repos/Cosmo}
health=${HEALTH_URL:-http://127.0.0.1:4000/health}

sha=$(git -C "$source_dir" rev-parse --verify "${1:-main}^{commit}")
dir=$root/releases/${sha:0:12}
mkdir -p "$root/releases"
echo "releasing $(git -C "$source_dir" log -1 --format='%h %s' "$sha") from $source_dir"
[[ -d $dir/.git ]] || git clone --quiet "$source_dir" "$dir"
git -C "$dir" checkout --quiet --detach "$sha"
(
	cd "$dir/cosmo_host"
	set +u
	# shellcheck disable=SC1091
	source /data/dev/env.sh
	set -u
	# What the unit runs (cosmo-host.service).
	export MIX_ENV=prod
	mix deps.get
	mix compile
	# The turn core and the verifiers run as processes of their own
	# (CosmoHost.Agent.Core.Port, CosmoHost.Agent.Verifier, CosmoHost.Agent.DistroVerifier).
	cargo build --release --manifest-path native/cosmo_kernel/Cargo.toml \
		--bin cosmo_turn_port --bin cosmo_verify_port --bin cosmo_distro_port --target-dir native/cosmo_kernel/target
	for bin in cosmo_turn_port cosmo_verify_port cosmo_distro_port; do
		install -D -m 755 "native/cosmo_kernel/target/release/$bin" "priv/native/$bin"
	done
	# The AgentOS side machine's port (CosmoHost.AgentOs). It stays unused until
	# the host env names a shared folder and a sidecar.
	cargo build --release --locked --manifest-path native/cosmo_agentos_port/Cargo.toml \
		--bin cosmo_agentos_port --target-dir native/cosmo_agentos_port/target
	install -D -m 755 native/cosmo_agentos_port/target/release/cosmo_agentos_port priv/native/cosmo_agentos_port
	# Rivet Actors: the actor host and the host's port to it (CosmoHost.Actors). Unused until
	# deploy/rivet.sh has set up the engine.
	cargo build --release --locked --manifest-path native/cosmo_actors/Cargo.toml \
		--bin cosmo_actors --target-dir native/cosmo_actors/target
	install -D -m 755 native/cosmo_actors/target/release/cosmo_actors priv/native/cosmo_actors
)

healthy() {
	local body ready
	for _ in $(seq 1 90); do
		# /health stays ok with a dead agent engine. /ready answers 503 for any dependency, so no -f: only the
		# agent tree, its between-turns part, the journal and the turn core decide here. An older release reports
		# none of the last three.
		if body=$(curl -fsS -m 5 "$health" 2>/dev/null) &&
			grep -q '"status":"ok"' <<<"$body" && grep -q '"native":"loaded"' <<<"$body" &&
			ready=$(curl -sS -m 5 "${health%/health}/ready" 2>/dev/null) &&
			grep -q '"agent_supervisor":"ok"' <<<"$ready" &&
			! grep -qE '"(agent_between_turns|journal|turn_core)":"down"' <<<"$ready"; then
			return 0
		fi
		sleep 2
	done
	return 1
}

previous=
[[ -e $root/current ]] && previous=$(readlink -f "$root/current")

rollback() {
	[[ -n $previous && $previous != "$dir" ]] || return 0
	echo "rolling back to $previous" >&2
	ln -sfn "$previous" "$root/current"
	sudo systemctl restart cosmo-host && healthy && echo "rolled back" >&2
}

# A prod host does not boot without SECRET_KEY_BASE: made once, kept across releases.
env_file=${COSMO_HOST_ENV:-$HOME/.omega-host/env}
if ! grep -q '^SECRET_KEY_BASE=.' "$env_file" 2>/dev/null; then
	mkdir -p "$(dirname "$env_file")"
	(
		umask 077
		printf '\nSECRET_KEY_BASE=%s\n' "$(head -c 48 /dev/urandom | base64 -w0)" >>"$env_file"
	)
	chmod 600 "$env_file"
	echo "wrote a new SECRET_KEY_BASE to $env_file"
fi

ln -sfn "$dir" "$root/current"
# A failed restart can leave the old process serving, so its health answer must not count as success.
if ! sudo systemctl restart cosmo-host; then
	echo "cosmo-host ${sha:0:12}: restart failed" >&2
	rollback || echo "current points at the previous release; restart cosmo-host by hand" >&2
	exit 1
fi
if healthy; then
	echo "cosmo-host now runs ${sha:0:12}"
	# The actor host runs from the release copy too, so it follows the release once installed.
	if systemctl is-enabled --quiet cosmo-actors 2>/dev/null; then
		sudo systemctl restart cosmo-actors || echo "cosmo-actors did not restart; restart it by hand" >&2
	fi
	exit 0
fi
echo "cosmo-host ${sha:0:12} is not healthy at $health (or /ready reports the agent engine down)" >&2
rollback || true
exit 1
