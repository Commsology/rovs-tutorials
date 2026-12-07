# Variant of ../1-vpc for a cluster that already exists in its own VPC.
# The VPC, the worker subnet and the zone's public gateway are read, never managed,
# so `terraform destroy` removes only the new prefix and the four new subnets.

data "ibm_resource_group" "rg" {
  name = var.resource_group_name
}

data "ibm_is_vpc" "vpc" {
  name = var.vpc_name
}

data "ibm_is_subnet" "worker" {
  name = var.worker_subnet_name
  vpc  = data.ibm_is_vpc.vpc.id
}

data "ibm_is_public_gateway" "zone" {
  name = var.public_gateway_name
}

resource "ibm_is_vpc_address_prefix" "fgt" {
  name = "${var.name_prefix}-fgt-prefix"
  vpc  = data.ibm_is_vpc.vpc.id
  zone = var.zone
  cidr = var.fgt_prefix_cidr
}

resource "ibm_is_subnet" "client" {
  name            = "${var.name_prefix}-client"
  vpc             = data.ibm_is_vpc.vpc.id
  zone            = var.zone
  ipv4_cidr_block = var.client_cidr
  resource_group  = data.ibm_resource_group.rg.id
  tags            = var.tags
  depends_on      = [ibm_is_vpc_address_prefix.fgt]
}

resource "ibm_is_subnet" "fgt_port1" {
  name            = "${var.name_prefix}-fgt-port1"
  vpc             = data.ibm_is_vpc.vpc.id
  zone            = var.zone
  ipv4_cidr_block = var.fgt_port1_cidr
  public_gateway  = data.ibm_is_public_gateway.zone.id
  resource_group  = data.ibm_resource_group.rg.id
  tags            = var.tags
  depends_on      = [ibm_is_vpc_address_prefix.fgt]
}

resource "ibm_is_subnet" "fgt_port3" {
  name            = "${var.name_prefix}-fgt-port3"
  vpc             = data.ibm_is_vpc.vpc.id
  zone            = var.zone
  ipv4_cidr_block = var.fgt_port3_cidr
  resource_group  = data.ibm_resource_group.rg.id
  tags            = var.tags
  depends_on      = [ibm_is_vpc_address_prefix.fgt]
}

resource "ibm_is_subnet" "fgt_port4" {
  name            = "${var.name_prefix}-fgt-port4"
  vpc             = data.ibm_is_vpc.vpc.id
  zone            = var.zone
  ipv4_cidr_block = var.fgt_port4_cidr
  resource_group  = data.ibm_resource_group.rg.id
  tags            = var.tags
  depends_on      = [ibm_is_vpc_address_prefix.fgt]
}
