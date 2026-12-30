#!/usr/bin/env bash
# Tell $COSMO_ALERT_WEBHOOK_URL that a unit has failed (cosmo-host-alert@.service).
set -u
unit=${1:?usage: cosmo-host-alert.sh UNIT}

if [[ -z ${COSMO_ALERT_WEBHOOK_URL:-} ]]; then
	echo "cosmo-host alert: $unit failed; COSMO_ALERT_WEBHOOK_URL is unset, nothing posted"
	exit 0
fi

body=$(printf '{"unit":"%s","host":"%s","time":"%s"}' "$unit" "$(uname -n)" "$(date -u +%Y-%m-%dT%H:%M:%SZ)")
curl -fsS -m 10 -H 'content-type: application/json' -d "$body" "$COSMO_ALERT_WEBHOOK_URL" >/dev/null
