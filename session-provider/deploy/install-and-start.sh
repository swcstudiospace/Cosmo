#!/usr/bin/env bash
# One-step (re)install + start for the KanbanOS peer bridge (Dual-Harness
# Waves 6+7, Muse side). Idempotent: safe to re-run after a VM renewal
# wipes the system layer (units live in /etc/systemd/system; everything
# else lives under $HOME and survives). See RESTORE.md.
set -euo pipefail
umask 077  # tokens and bridge.env are never group/world readable
BASE="${KBRIDGE_BASE:-$HOME/workspace/harness/kanbanos-bridge}"
mkdir -p "$BASE/run" "$BASE/logs"

# ---------------------------------------------------------------------------
# Wave-2 deployment modes (features 38/39/40):
#   --check          doctor: validate env, tokens, schemas, plane — no restart
#   --canary PORT    health-gated canary on an alternate port, then promote;
#                    a failed gate aborts with the live service untouched,
#                    a failed promote rolls back automatically
#   --rollback       restore the newest bridge.py backup + restart + gate
# No argument = the original idempotent install/restore below.
# ---------------------------------------------------------------------------
health_gate() {  # port -> 0 when /health answers READY
  local port="$1" tries="${2:-30}" h
  for _ in $(seq 1 "$tries"); do
    h="$(curl -s --max-time 3 "http://127.0.0.1:${port}/health" || true)"
    if printf '%s' "$h" | grep -q '"health": "READY"'; then
      printf '%s' "$h"
      return 0
    fi
    sleep 1
  done
  return 1
}

# The KBRIDGE_HOST_EXEC_SECRET_FILE override is no longer honoured: report
# one that points elsewhere instead of letting signatures stop verifying.
secret_override_ok() {
  local v="${KBRIDGE_HOST_EXEC_SECRET_FILE:-}"
  if [ -z "$v" ]; then
    v="$(grep -E '^KBRIDGE_HOST_EXEC_SECRET_FILE=' "$BASE/run/bridge.env" 2>/dev/null | tail -1 | cut -d= -f2- || true)"
  fi
  v="${v#[\"\']}"
  v="${v%[\"\']}"
  [ -z "$v" ] && return 0
  [ "$v" = "$BASE/run/host-exec-token" ] && return 0
  echo "GAP: KBRIDGE_HOST_EXEC_SECRET_FILE is no longer supported — move that secret to $BASE/run/host-exec-token (mode 600), then remove the setting" >&2
  return 1
}

doctor() {
  local gaps=0
  secret_override_ok || gaps=$((gaps+1))
  # Same lookup path as host_exec's BWRAP_PATH.
  PATH=/usr/bin:/bin command -v bwrap >/dev/null \
    && echo "ok: bwrap present (host_exec sandbox)" \
    || { echo "GAP: bwrap (bubblewrap) missing — host_exec refuses every command"; gaps=$((gaps+1)); }
  echo "doctor: BASE=$BASE"
  python3 -m py_compile "$BASE/src/muse_session_provider/provider.py" \
    && echo "ok: muse_session_provider compiles" || { echo "GAP: muse_session_provider does not compile"; gaps=$((gaps+1)); }
  for f in schemas/prompt-1.0.xsd schemas/event-1.0.xsd; do
    [ -s "$BASE/$f" ] && echo "ok: $f present" || { echo "GAP: $f missing"; gaps=$((gaps+1)); }
  done
  if [ -s "$BASE/run/bridge.env" ]; then
    for k in KBRIDGE_DB_URL KBRIDGE_NATS_HOST; do
      grep -q "^${k}=" "$BASE/run/bridge.env" \
        && echo "ok: bridge.env has $k" || { echo "GAP: bridge.env lacks $k"; gaps=$((gaps+1)); }
    done
  else
    echo "GAP: run/bridge.env missing"; gaps=$((gaps+1))
  fi
  for name in bridge-token seat-token operator-token host-exec-token; do
    if [ -s "$BASE/run/$name" ]; then
      [ "$(stat -c %a "$BASE/run/$name")" = "600" ] \
        && echo "ok: run/$name present (600)" \
        || { echo "GAP: run/$name mode is not 600"; gaps=$((gaps+1)); }
    else
      echo "GAP: run/$name missing or empty"; gaps=$((gaps+1))
    fi
  done
  curl -s --max-time 3 http://127.0.0.1:18222/healthz | grep -q '"status":"ok"' \
    && echo "ok: jetstream monitor answering" || { echo "GAP: NATS monitor not answering"; gaps=$((gaps+1)); }
  curl -s --max-time 3 -o /dev/null -w '%{http_code}' http://127.0.0.1:18000/ | grep -q '200' \
    && echo "ok: databend tunnel leg answering" || { echo "GAP: Databend tunnel leg not answering"; gaps=$((gaps+1)); }
  if [ "$gaps" -gt 0 ]; then
    echo "doctor: $gaps gap(s) — NOT safe to deploy"
    return 1
  fi
  echo "doctor: all checks pass"
}

newest_backup() {
  ls -td "$BASE"/muse_session_provider.bak-* 2>/dev/null | head -1
}

rollback() {
  local bak
  bak="$(newest_backup || true)"
  if [ -z "$bak" ]; then
    echo "rollback: no muse_session_provider.bak-* backup exists" >&2
    return 1
  fi
  echo "rollback: restoring $bak"
  rm -rf "$BASE/src/muse_session_provider"
  cp -a "$bak" "$BASE/src/muse_session_provider"
  systemctl restart harness-kanbanos-bridge.service
  if health_gate 18743 30 >/dev/null; then
    echo "rollback: live bridge READY on the restored build"
  else
    echo "rollback: FAILED — restored build did not reach READY" >&2
    return 1
  fi
}

canary() {
  local port="$1" ts bak canary_log canary_pid
  ts="$(date +%Y%m%d-%H%M%S)"
  bak="$BASE/muse_session_provider.bak-$ts"
  cp -a "$BASE/src/muse_session_provider" "$bak"
  echo "canary: backup at $bak"
  canary_log="$BASE/logs/canary-$ts.log"
  (
    # Read as data, like systemd's EnvironmentFile: never executed.
    while IFS='=' read -r k v || [ -n "$k" ]; do
      [[ "$k" =~ ^KBRIDGE_[A-Z0-9_]+$ ]] || continue
      case "$v" in \"*\"|\'*\') v="${v:1:${#v}-2}" ;; esac
      export "$k=$v"
    done < "$BASE/run/bridge.env"
    PYTHONPATH="$BASE/src${PYTHONPATH:+:$PYTHONPATH}" \
    KBRIDGE_LAUNCHER="${KBRIDGE_LAUNCHER:-$BASE/bridge.py}" \
    KBRIDGE_PORT="$port" KBRIDGE_LINK_ENABLED=0 \
    KBRIDGE_TAILNET_IP="" KBRIDGE_RUN_DIR="$BASE/run" \
      python3 -m muse_session_provider.server
  ) >"$canary_log" 2>&1 &
  canary_pid=$!
  if health_gate "$port" 60 >/dev/null; then
    echo "canary: READY on port $port — promoting"
    kill "$canary_pid" 2>/dev/null || true
    wait "$canary_pid" 2>/dev/null || true
    systemctl restart harness-kanbanos-bridge.service
    if health_gate 18743 30; then
      echo
      echo "canary: promoted — live bridge READY"
    else
      echo "canary: PROMOTE FAILED — automatic rollback" >&2
      KBRIDGE_BASE="$BASE" bash "$0" --rollback
      return 1
    fi
  else
    echo "canary: FAILED its health gate — aborting; live service untouched" >&2
    kill "$canary_pid" 2>/dev/null || true
    wait "$canary_pid" 2>/dev/null || true
    echo "canary log tail:" >&2
    tail -5 "$canary_log" >&2 || true
    return 1
  fi
}

case "${1:-}" in
  --check) doctor; exit $? ;;
  --rollback) rollback; exit $? ;;
  --canary) canary "${2:?usage: --canary PORT}"; exit $? ;;
  "") : ;;
  *) echo "usage: $0 [--check|--canary PORT|--rollback]" >&2; exit 2 ;;
esac

secret_override_ok || exit 1

# 1. Bridge tokens (OWNERSHIP row 20): generated once, mode 600, values
#    never printed. Rotation = replace the file + restart the bridge.
# F-4: host-exec-token is the wrapper-held HMAC secret (host_exec.py
# only; seat.py never reads it). All tokens are mode 600 — they must
# additionally be owned so the seat user cannot read operator-token
# or host-exec-token; same-user deployment weakens this separation.
for name in bridge-token seat-token operator-token host-exec-token; do
  if [ ! -s "$BASE/run/$name" ]; then
    python3 -c "import secrets; print(secrets.token_urlsafe(32))" > "$BASE/run/$name"
    echo "generated run/$name"
  fi
  chmod 600 "$BASE/run/$name"
done

# 2. Tailnet bind address + reverse-dial link config. The bridge listens on
#    loopback plus this VM's tailnet IP when one is assigned. Peer transport
#    is REVERSE-DIAL (Ove, 2026-12-21 03:17 AEDT): Serve cannot run on this
#    VM, so KanbanOS hosts the endpoint on the Mac and the bridge dials out
#    to it through the runtime's Tailscale tunnel proxy — see RESTORE.md.
#    The Mac's name is read from `tailscale status`, never guessed; an
#    operator-provided KBRIDGE_LINK_HOST in the environment wins.
TAILNET_IP="$(/opt/hatch/bin/tailscale ip 2>/dev/null | grep -E '^[0-9]+\.' | head -1 || true)"
MAC_NAME="$(/opt/hatch/bin/tailscale status 2>/dev/null | awk '$1=="oves-mac-mini"{print $1; exit}' || true)"
LINK_HOST="${KBRIDGE_LINK_HOST:-${MAC_NAME:-oves-mac-mini}}"
# Multi-target dialling + TLS name survive restores (bridge 1.2.0):
# operator-provided environment wins, else the values already recorded in
# run/bridge.env are carried forward into the regenerated file.
PREV_ENV="$BASE/run/bridge.env"
PREV_TARGETS="$(grep -E '^KBRIDGE_LINK_TARGETS=' "$PREV_ENV" 2>/dev/null | tail -1 | cut -d= -f2- || true)"
PREV_TLS_NAME="$(grep -E '^KBRIDGE_LINK_TLS_NAME=' "$PREV_ENV" 2>/dev/null | tail -1 | cut -d= -f2- || true)"
LINK_TARGETS="${KBRIDGE_LINK_TARGETS:-$PREV_TARGETS}"
LINK_TLS_NAME="${KBRIDGE_LINK_TLS_NAME:-$PREV_TLS_NAME}"
# Full MagicDNS names are the canonical address form (Ove, 2026-12-21):
# when the recorded TLS name is the full form of the short LINK_HOST,
# the fallback host uses the full name too.
case "$LINK_TLS_NAME" in
  "$LINK_HOST".*) LINK_HOST="$LINK_TLS_NAME" ;;
esac
# Plane endpoint keys (W3 cutover, 2026-12-21): the bridge's Databend/NATS
# legs live in bridge.env; carry them forward verbatim so a restore never
# silently reverts the bridge to the retired local plane. An operator
# value in the environment wins over the recorded one, as above.
PLANE_KEYS="KBRIDGE_DB_URL KBRIDGE_DB_USER KBRIDGE_DB_PASSWORD_FILE KBRIDGE_DB_ROLE KBRIDGE_NATS_HOST KBRIDGE_NATS_PORT KBRIDGE_NATS_TOKEN_FILE"
PLANE_ENV_LINES=""
for k in $PLANE_KEYS; do
  v="${!k:-$(grep -E "^${k}=" "$PREV_ENV" 2>/dev/null | tail -1 | cut -d= -f2- || true)}"
  if [ -n "$v" ]; then
    PLANE_ENV_LINES="${PLANE_ENV_LINES}${k}=${v}
"
  fi
done
# Tunnel proxy host (hostname ONLY — the credentialled proxy URL itself is
# never written to disk; the tunnel CONNECT needs no authorization, per the
# estate's proven ts-proxy.py helpers). systemd services do not inherit the
# agent shell's HTTPS_PROXY, so the bridge needs the host named explicitly.
TUNNEL_HOST="$(python3 -c "from urllib.parse import urlparse; import os; print(urlparse(os.environ.get('HTTPS_PROXY','')).hostname or '')" 2>/dev/null || true)"
NEW_ENV="$(mktemp "$BASE/run/bridge.env.XXXXXX")"
{
  if [ -n "$TAILNET_IP" ]; then
    echo "KBRIDGE_TAILNET_IP=$TAILNET_IP"
  fi
  echo "KBRIDGE_LINK_HOST=$LINK_HOST"
  echo "KBRIDGE_LINK_PORT=443"
  echo "KBRIDGE_LINK_PATH=/bridge/v1"
  if [ -n "$LINK_TLS_NAME" ]; then
    echo "KBRIDGE_LINK_TLS_NAME=$LINK_TLS_NAME"
  fi
  if [ -n "$LINK_TARGETS" ]; then
    echo "KBRIDGE_LINK_TARGETS=$LINK_TARGETS"
  fi
  if [ -n "$TUNNEL_HOST" ]; then
    echo "KBRIDGE_TUNNEL_PROXY_HOST=$TUNNEL_HOST"
  fi
  if [ -n "$PLANE_ENV_LINES" ]; then
    printf '%s' "$PLANE_ENV_LINES"
  fi
} > "$NEW_ENV"
# Every other KBRIDGE_ key already in bridge.env (launcher, seat
# capabilities, ceilings, timeouts, ...) is carried over and named below;
# anything else (PYTHONPATH, ...) is dropped. The tailnet IP is excluded:
# it is only ever what was detected above.
if [ -f "$PREV_ENV" ]; then
  KEPT="$(awk -F= 'FNR == NR { seen[$1] = 1; next }
    $1 ~ /^KBRIDGE_[A-Z0-9_]+$/ && $1 != "KBRIDGE_TAILNET_IP" && !($1 in seen)' "$NEW_ENV" "$PREV_ENV")"
  if [ -n "$KEPT" ]; then
    printf '%s\n' "$KEPT" >> "$NEW_ENV"
    echo "carried over from bridge.env: $(printf '%s\n' "$KEPT" | cut -d= -f1 | tr '\n' ' ')"
  fi
  DROPPED="$(awk -F= 'NF > 1 && !/^[[:space:]]*[#;]/ && $1 !~ /^KBRIDGE_[A-Z0-9_]+$/ { print $1 }' "$PREV_ENV" | tr '\n' ' ')"
  if [ -n "$DROPPED" ]; then
    echo "WARNING: dropped from bridge.env (not a KBRIDGE_ key): $DROPPED" >&2
  fi
fi
chmod 600 "$NEW_ENV"
mv "$NEW_ENV" "$BASE/run/bridge.env"
if [ -n "$TAILNET_IP" ]; then
  echo "tailnet bind: $TAILNET_IP"
else
  echo "no tailnet IPv4 found — loopback bind only"
fi
echo "reverse-dial link target: $LINK_HOST (wss, port 443, path /bridge/v1)"

# 3. Plane preconditions (the bridge degrades honestly without them, but
#    say so loudly at install time).
curl -s --max-time 3 http://127.0.0.1:18222/healthz | grep -q '"status":"ok"' \
  && echo "jetstream monitor: ok" || echo "WARNING: NATS monitor not answering (bridge will report DEGRADED)"
curl -s --max-time 3 -o /dev/null -w '%{http_code}' http://127.0.0.1:18000/ | grep -q '200' \
  && echo "databend tunnel leg: pass" || echo "WARNING: Databend tunnel leg not answering (bridge will report DEGRADED)"

# 4. systemd unit.
if systemctl is-system-running >/dev/null 2>&1 || [ "$(systemctl is-system-running 2>/dev/null)" = "degraded" ]; then
  install -m 644 "$(cd "$(dirname "$0")" && pwd)/harness-kanbanos-bridge.service" /etc/systemd/system/
  systemctl daemon-reload
  systemctl enable --now harness-kanbanos-bridge.service
  systemctl restart harness-kanbanos-bridge.service
else
  echo "no usable system systemd — start manually: PYTHONPATH=$BASE/src KBRIDGE_LAUNCHER=$BASE/bridge.py python3 -m muse_session_provider.server" >&2
  exit 1
fi

# 5. Health gate.
ok=""
for _ in $(seq 1 20); do
  if curl -s --max-time 3 http://127.0.0.1:18743/health | grep -q '"service": "kanbanos-bridge"'; then ok=1; break; fi
  sleep 1
done
if [ -z "$ok" ]; then
  echo "STOP: bridge health endpoint did not answer" >&2
  systemctl status harness-kanbanos-bridge.service --no-pager | head -20 >&2 || true
  exit 1
fi
curl -s http://127.0.0.1:18743/health
echo
echo "harness-kanbanos-bridge install complete (127.0.0.1:18743 + tailnet bind per run/bridge.env)"
