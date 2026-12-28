#!/usr/bin/env bash
# Origin: wanda
# Gives the Cosmo host its own guests: the image with cosmo-executor, the Nomad namespace, job, policy
# and token `cosmo-guest`, and a client certificate of its own.
#
#   sudo deploy/guests/install.sh [--user NAME]   set up, or bring up to date
#   sudo deploy/guests/install.sh --uninstall     take it out again
#
# It builds on the Kata runtimes and the Nomad that Wanda's deploy/guests/install.sh put on this
# machine (one Nomad serves both, each in its own namespace with its own token). It installs no
# software, restarts nothing and leaves Wanda's namespace alone. NAME is the account that runs the
# Cosmo host (default: the one that called sudo). It builds what is in this checkout as root's Docker,
# so run it only from a checkout you trust.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
executor=$(cd "$here/../../native/cosmo_executor" && pwd)
# What Wanda's install made.
wanda=/etc/wanda
ca=$wanda/tls/nomad-agent-ca.pem
management=$wanda/nomad-management.token
# What this script makes.
etc=/etc/cosmo-guest
env_file=$etc/guests.env
# The name of the namespace, the job, the policy, the token and the image.
name=cosmo-guest

die() {
  echo "install: $*" >&2
  exit 1
}
step() { echo "== $*"; }

usage="usage: install.sh [--user NAME] | install.sh --uninstall"
owner=${SUDO_USER:-}
uninstall=no
while (($#)); do
  case "$1" in
  --user) owner="${2:?$usage}" && shift 2 ;;
  --uninstall) uninstall=yes && shift ;;
  *) die "$usage" ;;
  esac
done
[[ $EUID -eq 0 ]] || die "run it with sudo"

for tool in docker nomad curl python3 openssl; do
  command -v "$tool" >/dev/null || die "$tool is missing"
done
for file in "$management" "$ca" "$wanda/tls/nomad-agent-ca-key.pem" \
  "$wanda/tls/global-cli-nomad.pem" "$wanda/tls/global-cli-nomad-key.pem"; do
  [[ -s $file ]] || die "$file is missing: install the Kata runtimes and Nomad first (Wanda's deploy/guests/install.sh)"
done
systemctl is-active --quiet wanda-nomad || die "Nomad (wanda-nomad) is not running"

# Nomad as root reaches it: with the guests' client certificate and first token.
export NOMAD_ADDR=https://127.0.0.1:4646 NOMAD_CACERT=$ca
export NOMAD_CLIENT_CERT=$wanda/tls/global-cli-nomad.pem NOMAD_CLIENT_KEY=$wanda/tls/global-cli-nomad-key.pem
NOMAD_TOKEN=$(cat "$management")
export NOMAD_TOKEN
api() { curl -fsS --cacert "$NOMAD_CACERT" --cert "$NOMAD_CLIENT_CERT" --key "$NOMAD_CLIENT_KEY" "$@"; }
# The token reaches curl through a pipe: every account can read a process's arguments.
asked() { api -H @<(printf 'X-Nomad-Token: %s\n' "$NOMAD_TOKEN") "$@"; }

delete_tokens() {
  local accessor
  for accessor in $(nomad acl token list -json |
    python3 -I -c 'import json,sys;print("\n".join(t["AccessorID"] for t in json.load(sys.stdin) if t["Name"]==sys.argv[1]))' "$name"); do
    nomad acl token delete "$accessor" >/dev/null
  done
}

# Every job in the namespace, the dispatched ones before the one they come from.
purge_jobs() {
  local job
  for job in $(asked "$NOMAD_ADDR/v1/jobs?namespace=$name" |
    python3 -I -c 'import json,sys;print("\n".join(sorted((j["ID"] for j in json.load(sys.stdin)),reverse=True)))'); do
    nomad job stop -namespace "$name" -purge -detach -yes "$job" >/dev/null
  done
}

if [[ $uninstall == yes ]]; then
  step "removing the namespace, its jobs and guests"
  purge_jobs
  delete_tokens
  ! nomad acl policy info "$name" >/dev/null 2>&1 || nomad acl policy delete "$name"
  if nomad namespace status "$name" >/dev/null 2>&1; then
    # Nomad refuses while a guest of a purged job is still ending.
    for _ in $(seq 300); do
      ! nomad namespace delete "$name" >/dev/null 2>&1 || break
      sleep 0.2
    done
    ! nomad namespace status "$name" >/dev/null 2>&1 || die "the namespace $name could not be deleted"
  fi
  docker images -q "$name" | sort -u | xargs -r docker rmi -f >/dev/null
  rm -rf "$etc"
  echo "Taken out."
  exit 0
fi

[[ -n $owner && $owner != root ]] || die "name the account that runs the Cosmo host: --user NAME"
id -u "$owner" >/dev/null 2>&1 || die "there is no user $owner"
runtimes=$(docker info --format '{{range $name, $_ := .Runtimes}}{{$name}} {{end}}')
[[ $runtimes == *kata-linux* && $runtimes == *kata-asterinas* ]] || die "Docker has no Kata runtimes"

step "the guest image"
built=$(docker build -q -f "$here/Dockerfile" "$executor")
# A tag that names these contents: a guest that is started again keeps the image it was made with.
image=$name:${built#sha256:}
docker tag "$built" "$image"

step "namespace, policy and job"
nomad namespace apply -description "Cosmo's guests" "$name"
nomad acl policy apply -description "What the Cosmo host can do" "$name" "$here/host-policy.hcl"
nomad job run -detach -var "image=$image" "$here/cosmo-guest.nomad.hcl"

step "the host's certificate and token"
install -d -m 0755 "$etc" "$etc/tls"
install -m 0644 "$ca" "$etc/tls/ca.pem"
# A certificate that is missing, ends within 90 days or is of an earlier authority is made again.
if [[ ! -s $etc/tls/client-key.pem ]] ||
  ! openssl x509 -noout -checkend $((90 * 86400)) -in "$etc/tls/client.pem" >/dev/null 2>&1 ||
  ! openssl verify -CAfile "$ca" "$etc/tls/client.pem" >/dev/null 2>&1; then
  fresh=$(mktemp -d "$etc/tls/new.XXXXXX")
  (cd "$fresh" && nomad tls cert create -cli -days 825 -ca="$ca" -key="$wanda/tls/nomad-agent-ca-key.pem")
  mv "$fresh/global-cli-nomad.pem" "$etc/tls/client.pem"
  mv "$fresh/global-cli-nomad-key.pem" "$etc/tls/client-key.pem"
  rm -rf "$fresh"
fi
chmod 0644 "$etc/tls/client.pem"
chown "$owner" "$etc/tls/client-key.pem"
chmod 0400 "$etc/tls/client-key.pem"
token=
# Read, not sourced: the file is the host account's, and this runs as root.
[[ ! -s $env_file ]] || token=$(sed -n 's/^COSMO_NOMAD_TOKEN=//p' "$env_file" | tail -n 1)
# A token that Nomad no longer takes is replaced.
[[ -z $token ]] || NOMAD_TOKEN=$token asked "$NOMAD_ADDR/v1/acl/token/self" >/dev/null 2>&1 || token=
if [[ -z $token ]]; then
  delete_tokens
  token=$(nomad acl token create -name="$name" -policy="$name" -json |
    python3 -I -c 'import json,sys;print(json.load(sys.stdin)["SecretID"])')
fi
[[ -n $token ]] || die "Nomad made no token"
# A fresh file with a private mode, replaced whole: no window where the token is world-readable.
env_new=$(mktemp "$etc/guests.env.XXXXXX")
(
  umask 077
  printf 'COSMO_NOMAD_%s\n' "ADDR=$NOMAD_ADDR" "TOKEN=$token" "CACERT=$etc/tls/ca.pem" \
    "CLIENT_CERT=$etc/tls/client.pem" "CLIENT_KEY=$etc/tls/client-key.pem" >"$env_new"
)
chown "$owner" "$env_new"
chmod 0400 "$env_new"
mv "$env_new" "$env_file"

step "a guest of each kernel, through Nomad, with the host's token and certificate"
NOMAD_TOKEN=$token
NOMAD_CLIENT_CERT=$etc/tls/client.pem NOMAD_CLIENT_KEY=$etc/tls/client-key.pem
for kernel in linux asterinas; do # each kernel's guest must start, answer and end
  key=install-$kernel-$RANDOM$RANDOM
  job=$(asked -X POST "$NOMAD_ADDR/v1/job/$name/dispatch?namespace=$name" \
    -d "{\"Meta\":{\"session\":\"$key\",\"kernel\":\"$kernel\"},\"IdPrefixTemplate\":\"$key\"}" |
    python3 -I -c 'import json,sys;print(json.load(sys.stdin)["DispatchedJobID"])')
  allocations="$NOMAD_ADDR/v1/job/${job//\//%2F}/allocations?namespace=$name"
  allocation=
  for _ in $(seq 300); do
    allocation=$(asked "$allocations" |
      python3 -I -c 'import json,sys;print(next((a["ID"] for a in json.load(sys.stdin) if a["ClientStatus"]=="running"),""))')
    [[ -z $allocation ]] || break
    sleep 0.2
  done
  [[ -n $allocation ]] || die "no $kernel guest started; see: nomad job status -namespace $name $job"
  inside() { timeout 60 nomad alloc exec -namespace "$name" -i=false -t=false -task guest "$allocation" "$@"; }
  echo "$kernel: $(inside uname -srm)"
  # The network must be the loopback interface and nothing else.
  interfaces=$(inside sh -c '/sbin/ip -o link | cut -d: -f2 | tr -d " " | sort | tr "\n" " "')
  [[ $interfaces == "lo " ]] || die "the $kernel guest has these network interfaces: $interfaces"
  inside sh -c '! touch /usr/local/bin/probe 2>/dev/null' || die "the $kernel guest's root is writable"
  inside cosmo-executor --sole --wipe --root /alloc/data
  # The guest goes and takes this command with it, so Nomad is asked whether it ended.
  inside cosmo-executor --sole --end || true
  ended=
  for _ in $(seq 150); do
    ended=$(asked "$allocations" |
      python3 -I -c 'import json,sys;print(all(a["ClientStatus"] in ("complete","failed","lost") for a in json.load(sys.stdin)))')
    [[ $ended != True ]] || break
    sleep 0.2
  done
  [[ $ended == True ]] || die "the $kernel guest did not end"
done

echo
echo "Done. Opt in by setting COSMO_GUESTS_ENV=$env_file for the Cosmo host that runs as $owner, then restart it."
