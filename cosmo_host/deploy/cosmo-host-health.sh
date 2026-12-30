#!/usr/bin/env bash
# Restart cosmo-host after HEALTH_FAILS failed probes in a row. Restart=always cannot see a live
# BEAM that answers with errors (on 2026-12-25 it served a CompileError page for about 31 hours).
set -u
url=${HEALTH_URL:-http://127.0.0.1:4000/health}
limit=${HEALTH_FAILS:-3}
count=${STATE_DIRECTORY:-/var/lib/cosmo-host-health}/failures

# /health stays ok with a dead agent engine. /ready answers 503 for any dependency, so no -f, and only what
# a restart can mend counts: not the journal (a full disk stays full) and not a remote dependency.
if body=$(curl -fsS -m 10 "$url" 2>/dev/null) &&
	grep -q '"status":"ok"' <<<"$body" && grep -q '"native":"loaded"' <<<"$body" &&
	ready=$(curl -sS -m 10 "${url%/health}/ready" 2>/dev/null) &&
	grep -q '"agent_supervisor":"ok"' <<<"$ready" && ! grep -q '"turn_core":"down"' <<<"$ready"; then
	rm -f "$count"
	exit 0
fi

n=$(($(cat "$count" 2>/dev/null || echo 0) + 1))
echo "cosmo-host health: probe $n of $limit failed ($url)"
if ((n < limit)); then
	echo "$n" >"$count"
	exit 0
fi
rm -f "$count"
echo "cosmo-host health: restarting cosmo-host"
if systemctl is-failed --quiet cosmo-host.service; then
	# systemd gave up (start limit), and try-restart does nothing to a failed unit.
	systemctl reset-failed cosmo-host.service
	systemctl start cosmo-host.service
else
	# try-restart: a host an operator stopped stays stopped.
	${RESTART_CMD:-systemctl try-restart cosmo-host.service}
fi
