#!/usr/bin/env bash
# ROVS example: create three VMs on the Layer 2 Primary networks.
#   factory-web00, factory-web01  -> namespace green, network green-net (10.203.0.0/24)
#   factory-app00                 -> namespace white, network white-net (10.203.1.0/24)
#
# Usage:
#   export VM_PASSWORD='<choose one>'
#   export SSH_PUBKEY="$(cat ~/.ssh/id_rsa.pub)"
#   ./deploy-vms.sh [--dry-run]
#
# Run after the namespaces and networks exist (shared file, no pods):
#   oc apply -f ../00-namespaces-udn.yaml
#
# Needs: oc (logged in), sed. VMs need bare-metal workers, which ROVS always has.

set -euo pipefail

DRY_RUN=false
[ "${1:-}" = "--dry-run" ] && DRY_RUN=true

: "${VM_PASSWORD:?Set VM_PASSWORD}"
: "${SSH_PUBKEY:?Set SSH_PUBKEY, for example SSH_PUBKEY=\"\$(cat ~/.ssh/id_rsa.pub)\"}"

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TEMPLATE="$HERE/vm-template.yaml"

command -v oc >/dev/null 2>&1 || {
  echo "Missing required command: oc" >&2
  exit 1
}

# Escape characters that are special in the sed replacement ( | & \ ).
esc() { printf '%s' "$1" | sed -e 's/[|&\\]/\\&/g'; }

render() { # name namespace network
  sed -e "s|\${VM_NAME}|$(esc "$1")|g" \
    -e "s|\${VM_NAMESPACE}|$(esc "$2")|g" \
    -e "s|\${NETWORK_NAME}|$(esc "$3")|g" \
    -e "s|\${VM_PASSWORD}|$(esc "$VM_PASSWORD")|g" \
    -e "s|\${SSH_PUBKEY}|$(esc "$SSH_PUBKEY")|g" \
    "$TEMPLATE"
}

for spec in "factory-web00 green green-net" "factory-web01 green green-net" "factory-app00 white white-net"; do
  # shellcheck disable=SC2086
  set -- $spec
  echo "== $1 ($2 / $3)"
  if [ "$DRY_RUN" = true ]; then
    render "$1" "$2" "$3" | oc apply --dry-run=client --validate=false -f -
  else
    render "$1" "$2" "$3" | oc apply -f -
  fi
done

if [ "$DRY_RUN" = false ]; then
  cat <<'EOF'

Watch them start (the disks are cloned from the cluster image; about a minute):
  oc get vmi -A
Each VM address is the IP column. From the FortiGate CLI (the route comes from BGP):
  get router info routing-table bgp
  execute ping <address>
EOF
fi
