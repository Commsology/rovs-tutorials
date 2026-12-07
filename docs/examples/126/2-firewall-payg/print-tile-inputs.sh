#!/usr/bin/env bash
# Stage 2a (PAYG): print every value you paste into the IBM Cloud catalog tile
#   "Fortinet FortiGate-VM NGFW - A/P HA (IBM reseller)"   (pay-as-you-go, billed by IBM)
# and create the SSH key the tile asks for.
#
# Values come from the stage 1 Terraform outputs. Nothing is created except the SSH key.
#
# Usage: ./print-tile-inputs.sh [--create-key]
#   FGT_NAME       default: <name_prefix>fgt   (lowercase, a random suffix is added by the tile)
#   SSH_KEY_NAME   default: <name_prefix>-fgt-key
#   SSH_PUBKEY     default: ~/.ssh/id_rsa.pub  (only used with --create-key)
#   VPC_STATE_DIR  default: ../1-vpc
#   FGT1_PORT2_IP  default: .250 in the worker subnet
#   FGT2_PORT2_IP  default: .251 in the worker subnet

set -euo pipefail

CREATE_KEY=false
[ "${1:-}" = "--create-key" ] && CREATE_KEY=true

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VPC_STATE_DIR="${VPC_STATE_DIR:-$HERE/../1-vpc}"

for bin in terraform jq; do
  command -v "$bin" >/dev/null 2>&1 || {
    echo "Missing required command: $bin" >&2
    exit 1
  }
done

OUT="$(terraform -chdir="$VPC_STATE_DIR" output -json)" || {
  echo "Could not read outputs from $VPC_STATE_DIR. Run 'terraform apply' in 1-vpc first." >&2
  exit 1
}
tf() { jq -r ".$1.value" <<<"$OUT"; }

# Host N of a /24, for example host 10.250.1.0/24 4 -> 10.250.1.4
host() {
  local cidr="$1" n="$2" base
  [ "${cidr#*/}" = "24" ] || {
    echo "Subnet $cidr is not a /24. The tile has one NETMASK for all ports (255.255.255.0)." >&2
    exit 1
  }
  base="${cidr%/*}"
  echo "${base%.*}.$n"
}

REGION="$(tf region)"
ZONE="$(tf zone)"
RG="$(tf resource_group_name)"
VPC_NAME="$(tf vpc_name)"
PREFIX="${VPC_NAME%-vpc}"
FGT_NAME="${FGT_NAME:-${PREFIX//[^a-z0-9]/}fgt}"
SSH_KEY_NAME="${SSH_KEY_NAME:-${PREFIX}-fgt-key}"
SSH_PUBKEY="${SSH_PUBKEY:-$HOME/.ssh/id_rsa.pub}"

P1="$(tf fgt_port1_cidr)"
P3="$(tf fgt_port3_cidr)"
P4="$(tf fgt_port4_cidr)"
WORKER_CIDR="$(tf worker_cidr)"
FGT1_PORT2_IP="${FGT1_PORT2_IP:-$(host "$WORKER_CIDR" 250)}"
FGT2_PORT2_IP="${FGT2_PORT2_IP:-$(host "$WORKER_CIDR" 251)}"

if [ "$CREATE_KEY" = true ]; then
  command -v ibmcloud >/dev/null 2>&1 || {
    echo "Missing required command: ibmcloud" >&2
    exit 1
  }
  ibmcloud target -r "$REGION" -g "$RG" >/dev/null
  if ibmcloud is key "$SSH_KEY_NAME" >/dev/null 2>&1; then
    echo "SSH key $SSH_KEY_NAME already exists in $REGION."
  else
    ibmcloud is key-create "$SSH_KEY_NAME" @"$SSH_PUBKEY" --resource-group-name "$RG"
  fi
fi

cat <<EOF
Catalog tile: Fortinet FortiGate-VM NGFW - A/P HA (IBM reseller)
Deployment target: IBM Cloud   Delivery method: Terraform   Engine: Schematics

Paste these values:

  CATALOG_OFFERING_PLAN_CRN   Pick in the UI: license (ATP/UTP/Enterprise) and size. PERMANENT.
  CLUSTER_NAME                $FGT_NAME
  REGION                      $REGION
  ZONE                        $ZONE
  VPC                         $VPC_NAME
  RESOURCE_GRP                $RG
  SSH_PUBLIC_KEY              $SSH_KEY_NAME
  IBMCLOUD_API_KEY            <your API key>
  SUBNET_1                    $(tf fgt_port1_subnet_id)
  SUBNET_2                    $(tf worker_subnet_id)   <- the WORKER subnet, not a new one
  SUBNET_3                    $(tf fgt_port3_subnet_id)
  SUBNET_4                    $(tf fgt_port4_subnet_id)
  PUBLIC_GATEWAY_ID           $(tf fgt_public_gateway_id)
  NETMASK                     255.255.255.0

  FGT1_STATIC_IP_PORT1        $(host "$P1" 4)
  FGT1_STATIC_IP_PORT2        $FGT1_PORT2_IP
  FGT1_STATIC_IP_PORT3        $(host "$P3" 4)
  FGT1_STATIC_IP_PORT4        $(host "$P4" 4)
  FGT1_PORT4_MGMT_GATEWAY     $(host "$P4" 1)

  FGT2_STATIC_IP_PORT1        $(host "$P1" 5)
  FGT2_STATIC_IP_PORT2        $FGT2_PORT2_IP
  FGT2_STATIC_IP_PORT3        $(host "$P3" 5)
  FGT2_STATIC_IP_PORT4        $(host "$P4" 5)
  FGT2_PORT4_MGMT_GATEWAY     $(host "$P4" 1)

After the Schematics log shows "Terraform commands successful" and "Cart creation successful":
  export FGT_NAME=$FGT_NAME
  export FGT1_PORT2_IP=$FGT1_PORT2_IP
  export FGT2_PORT2_IP=$FGT2_PORT2_IP
  ./configure-after-deploy.sh --dry-run
EOF
