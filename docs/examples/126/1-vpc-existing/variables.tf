variable "region" {
  description = "Region of the existing VPC"
  type        = string
}

variable "zone" {
  description = "Zone of the existing worker subnet"
  type        = string
}

variable "resource_group_name" {
  description = "Resource group for the new prefix and subnets"
  type        = string
}

variable "name_prefix" {
  description = "Prefix for every new resource name"
  type        = string
  default     = "flash"
}

variable "vpc_name" {
  description = "Name of the existing VPC that holds the cluster"
  type        = string
}

variable "worker_subnet_name" {
  description = "Name of the existing worker subnet. FortiGate port2 goes here. Must be a /24."
  type        = string
}

variable "public_gateway_name" {
  description = "Name of the existing public gateway in the zone. A VPC allows one per zone; the port1 subnet reuses it."
  type        = string
}

variable "admin_cidr" {
  description = "CIDR allowed to reach the FortiGate GUI (443) and SSH (22). Use your /32."
  type        = string
  validation {
    condition     = can(cidrhost(var.admin_cidr, 0))
    error_message = "admin_cidr must be a valid CIDR, for example 203.0.113.10/32."
  }
}

variable "fgt_prefix_cidr" {
  description = "New address prefix for the client and FortiGate subnets. Must not overlap any prefix in the VPC or on its transit gateways."
  type        = string
}

variable "client_cidr" {
  description = "Client (jump host) subnet, inside fgt_prefix_cidr"
  type        = string
}

variable "fgt_port1_cidr" {
  description = "FortiGate port1 (public / untrust) subnet, inside fgt_prefix_cidr"
  type        = string
}

variable "fgt_port3_cidr" {
  description = "FortiGate port3 (HA heartbeat) subnet, inside fgt_prefix_cidr"
  type        = string
}

variable "fgt_port4_cidr" {
  description = "FortiGate port4 (HA management) subnet, inside fgt_prefix_cidr"
  type        = string
}

variable "tags" {
  type    = list(string)
  default = ["flash-build"]
}
