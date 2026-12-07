#!/usr/bin/env bash
# Stage 2b (PAYG): finish the FortiGate set-up after the catalog tile deployment.
#
# The tile builds each FortiGate with virtual network interfaces (VNIs), not legacy
# instance network interfaces, so every lookup and update below uses VNI commands.
# It finds the tile's resources by the names the tile gives them:
#   <FGT_NAME>-fortigate1-<suffix>, <FGT_NAME>-fortigate2-<suffix>   instances
#   <FGT_NAME>-fgt1-interface2-<suffix>, <FGT_NAME>-fgt2-interface2-<suffix>   port2 VNIs
#   <FGT_NAME>-sg-public-<suffix>    security group on port1 and port4
#   <FGT_NAME>-sg-private-<suffix>   security group on port2 and port3
#
# What it does:
#   1. Public security group: allows HTTPS and SSH from admin_cidr. Tile version 8.0.2 creates
#      no inbound HTTPS or SSH rule, so until this runs the GUI and SSH cannot be reached.
#      If an older tile version made a rule that allows HTTPS from 0.0.0.0/0, it is deleted.
#   2. Private security group: allows BGP in from the worker subnet, all traffic in from the
#      client subnet and from the UDN supernet, and all traffic out to the worker subnet and
#      to the UDN supernet. The tile allows port2 to talk only to the other FortiGate, so
#      without these rules the FortiGate cannot start a connection to a worker, pod or VM,
#      and a pod or VM cannot start one through the FortiGate.
#   3. Turns on IP spoofing on the port2 VNI of both FortiGates.
#      IBM says this needs the IAM role "IP Spoofing Operator".
#   4. Writes fortigate-bgp.txt, the FortiGate CLI for BGP, a static route back to the
#      client subnet through port2, and the client-to-udn and udn-to-udn policies.
#
# It creates no VPC route.
#
# Usage: ./configure-after-deploy.sh [--dry-run]
#
# Required environment:
#   FGT_NAME       the CLUSTER_NAME you gave the tile (without the random suffix)
#   FGT1_PORT2_IP  FortiGate 1 port2 address (as given to the tile)
#   FGT2_PORT2_IP  FortiGate 2 port2 address (as given to the tile)
# Optional:
#   UDN_SUPERNET   default 10.203.0.0/16 (must be a /16)
#   VPC_STATE_DIR  default ../1-vpc

set -euo pipefail

DRY_RUN=false
[ "${1:-}" = "--dry-run" ] && DRY_RUN=true

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VPC_STATE_DIR="${VPC_STATE_DIR:-$HERE/../1-vpc}"
UDN_SUPERNET="${UDN_SUPERNET:-10.203.0.0/16}"
: "${FGT_NAME:?Set FGT_NAME to the CLUSTER_NAME you gave the tile}"
: "${FGT1_PORT2_IP:?Set FGT1_PORT2_IP}"
: "${FGT2_PORT2_IP:?Set FGT2_PORT2_IP}"

for bin in ibmcloud jq terraform; do
  command -v "$bin" >/dev/null 2>&1 || {
    echo "Missing required command: $bin" >&2
    exit 1
  }
done

# Run a command, or only print it with --dry-run.
run() {
  echo "+ $*"
  if [ "$DRY_RUN" = false ]; then
    "$@"
  fi
}
# Same, but keep going if it fails (for example when a rule already exists).
run_soft() {
  run "$@" || echo "  (failed or already present, continuing)"
}

OUT="$(terraform -chdir="$VPC_STATE_DIR" output -json)" || {
  echo "Could not read outputs from $VPC_STATE_DIR." >&2
  exit 1
}
tf() { jq -r ".$1.value" <<<"$OUT"; }

REGION="$(tf region)"
RG="$(tf resource_group_name)"
VPC_ID="$(tf vpc_id)"
WORKER_CIDR="$(tf worker_cidr)"
CLIENT_CIDR="$(tf client_cidr)"
ADMIN_CIDR="$(tf admin_cidr)"

# Dotted netmask for a /24 (the design uses /24 everywhere)
net_mask() {
  local cidr="$1"
  [ "${cidr#*/}" = "24" ] || {
    echo "$cidr is not a /24" >&2
    exit 1
  }
  echo "${cidr%/*} 255.255.255.0"
}
[ "${UDN_SUPERNET#*/}" = "16" ] || {
  echo "UDN_SUPERNET $UDN_SUPERNET is not a /16" >&2
  exit 1
}

ibmcloud target -r "$REGION" -g "$RG" >/dev/null

# Pick exactly one resource whose name starts with "<FGT_NAME>-<middle>-" from a JSON list.
one_by_prefix() { # json-list middle
  local hits
  hits="$(jq -c --arg p "${FGT_NAME}-$2-" '[.[] | select(.name | startswith($p))]' <<<"$1")"
  [ "$(jq 'length' <<<"$hits")" -eq 1 ] || {
    echo "Expected one resource named ${FGT_NAME}-$2-<suffix>, found $(jq 'length' <<<"$hits")." >&2
    echo "Check FGT_NAME, and that the tile deployment has finished." >&2
    exit 1
  }
  jq -c '.[0]' <<<"$hits"
}

# 1. The two instances (only to confirm the tile has finished)
# The tile can put its resources in the Default group whatever RESOURCE_GRP says, and the
# list commands show only the targeted group, so search every group.
INSTANCES="$(ibmcloud is instances --all-resource-groups --output json)"
FGT1_ID="$(one_by_prefix "$INSTANCES" fortigate1 | jq -r '.id')"
FGT2_ID="$(one_by_prefix "$INSTANCES" fortigate2 | jq -r '.id')"
echo "FortiGate 1: $FGT1_ID   FortiGate 2: $FGT2_ID"

# 2. Security groups, in this VPC only
SGS="$(ibmcloud is security-groups --vpc "$VPC_ID" --all-resource-groups --output json)"
PUBLIC_SG="$(one_by_prefix "$SGS" sg-public | jq -r '.id')"
PRIVATE_SG="$(one_by_prefix "$SGS" sg-private | jq -r '.id')"
echo "Public SG: $PUBLIC_SG   Private SG: $PRIVATE_SG"

run_soft ibmcloud is security-group-rule-add "$PUBLIC_SG" inbound tcp --port-min 443 --port-max 443 --remote "$ADMIN_CIDR"
run_soft ibmcloud is security-group-rule-add "$PUBLIC_SG" inbound tcp --port-min 22 --port-max 22 --remote "$ADMIN_CIDR"

# Delete the tile's "HTTPS from anywhere" rule, but only once an HTTPS rule for admin_cidr
# exists, so a failed add above never locks you out of the GUI.
PUBLIC_RULES="$(ibmcloud is security-group "$PUBLIC_SG" --output json)"
https_rules_from() { # cidr
  jq -r --arg c "$1" '.rules[] | select(.direction=="inbound" and .protocol=="tcp"
    and .port_min==443 and .port_max==443 and (.remote.cidr_block // "")==$c) | .id' <<<"$PUBLIC_RULES"
}
OPEN_HTTPS_RULES="$(https_rules_from 0.0.0.0/0)"
if [ -n "$OPEN_HTTPS_RULES" ]; then
  if [ "$DRY_RUN" = true ] || [ -n "$(https_rules_from "$ADMIN_CIDR")" ]; then
    for RULE in $OPEN_HTTPS_RULES; do
      run ibmcloud is security-group-rule-delete "$PUBLIC_SG" "$RULE" -f
    done
  else
    echo "No HTTPS rule for $ADMIN_CIDR found. Keeping the tile's HTTPS-from-anywhere rule." >&2
  fi
fi

run_soft ibmcloud is security-group-rule-add "$PRIVATE_SG" inbound tcp --port-min 179 --port-max 179 --remote "$WORKER_CIDR"
run_soft ibmcloud is security-group-rule-add "$PRIVATE_SG" inbound icmp_tcp_udp --remote "$CLIENT_CIDR"
run_soft ibmcloud is security-group-rule-add "$PRIVATE_SG" inbound icmp_tcp_udp --remote "$UDN_SUPERNET"
run_soft ibmcloud is security-group-rule-add "$PRIVATE_SG" outbound icmp_tcp_udp --remote "$WORKER_CIDR"
run_soft ibmcloud is security-group-rule-add "$PRIVATE_SG" outbound icmp_tcp_udp --remote "$UDN_SUPERNET"

# 3. IP spoofing on the port2 VNI of both nodes
VNIS="$(ibmcloud is virtual-network-interfaces --all-resource-groups --output json)"
for N in 1 2; do
  VNI="$(one_by_prefix "$VNIS" "fgt${N}-interface2")"
  VNI_ID="$(jq -r '.id' <<<"$VNI")"
  VNI_NAME="$(jq -r '.name' <<<"$VNI")"
  VNI_IP="$(jq -r '.primary_ip.address' <<<"$VNI")"
  WANT_IP="FGT${N}_PORT2_IP"
  [ "$VNI_IP" = "${!WANT_IP}" ] || {
    echo "VNI $VNI_NAME has address $VNI_IP, but $WANT_IP is ${!WANT_IP}." >&2
    exit 1
  }
  run ibmcloud is virtual-network-interface-update "$VNI_ID" --name "$VNI_NAME" --allow-ip-spoofing true
done

# 4. FortiGate CLI for BGP, routes and policies. Paste it on the ACTIVE node; HA copies it.
# No router-id is set: the BGP settings are copied to both nodes, so a fixed router-id
# would name FortiGate 1's address on FortiGate 2 as well. FortiOS picks one per node.
# The neighbor-range accepts a session from every worker in the worker subnet.
# next-hop-self: without it the FortiGate passes one worker's UDN routes to the other workers
# with that worker as next hop, so traffic between UDNs goes from worker to worker and never
# reaches the udn-to-udn policy.
# Static route 2: the FortiGate's default route leaves through port1, so without a route
# back to the client subnet through port2 its reverse-path check drops client traffic.
read -r WORKER_NET WORKER_MASK <<<"$(net_mask "$WORKER_CIDR")"
WORKER_GW="${WORKER_NET%.*}.1"
read -r CLIENT_NET CLIENT_MASK <<<"$(net_mask "$CLIENT_CIDR")"
UDN_NET="${UDN_SUPERNET%/*}"
cat >"$HERE/fortigate-bgp.txt" <<EOF
config router bgp
    set as 64513
    set ebgp-multipath enable
    config neighbor-group
        edit "cluster-workers"
            set remote-as 64512
            set next-hop-self enable
            set soft-reconfiguration enable
        next
    end
    config neighbor-range
        edit 1
            set prefix $WORKER_NET $WORKER_MASK
            set max-neighbor-num 32
            set neighbor-group "cluster-workers"
        next
    end
end

config router static
    edit 2
        set dst $CLIENT_NET $CLIENT_MASK
        set gateway $WORKER_GW
        set device "port2"
    next
end

config firewall address
    edit "udn-supernet"
        set subnet $UDN_NET 255.255.0.0
    next
    edit "client-subnet"
        set subnet $CLIENT_NET $CLIENT_MASK
    next
end

config firewall policy
    edit 10
        set name "client-to-udn"
        set srcintf "port2"
        set dstintf "port2"
        set srcaddr "client-subnet"
        set dstaddr "udn-supernet"
        set action accept
        set schedule "always"
        set service "ALL"
        set nat enable
    next
    edit 30
        set name "udn-to-udn"
        set srcintf "port2"
        set dstintf "port2"
        set srcaddr "udn-supernet"
        set dstaddr "udn-supernet"
        set action accept
        set schedule "always"
        set service "ALL"
        set nat disable
    next
end
EOF
echo "Wrote $HERE/fortigate-bgp.txt"
echo
echo "Next: log in to the active FortiGate and paste fortigate-bgp.txt into the CLI."
