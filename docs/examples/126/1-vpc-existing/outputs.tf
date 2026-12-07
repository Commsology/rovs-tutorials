# Same output names as ../1-vpc, so the stage 2 scripts run unchanged with VPC_STATE_DIR=../1-vpc-existing.

output "region" { value = var.region }
output "zone" { value = var.zone }
output "resource_group_name" { value = var.resource_group_name }
output "vpc_id" { value = data.ibm_is_vpc.vpc.id }
output "vpc_name" { value = data.ibm_is_vpc.vpc.name }

output "worker_subnet_id" { value = data.ibm_is_subnet.worker.id }
output "worker_cidr" { value = data.ibm_is_subnet.worker.ipv4_cidr_block }
output "client_subnet_id" { value = ibm_is_subnet.client.id }
output "client_cidr" { value = var.client_cidr }
output "admin_cidr" { value = var.admin_cidr }
output "fgt_public_gateway_id" { value = data.ibm_is_public_gateway.zone.id }

output "fgt_port1_cidr" { value = var.fgt_port1_cidr }
output "fgt_port3_cidr" { value = var.fgt_port3_cidr }
output "fgt_port4_cidr" { value = var.fgt_port4_cidr }
output "fgt_port1_subnet_id" { value = ibm_is_subnet.fgt_port1.id }
output "fgt_port3_subnet_id" { value = ibm_is_subnet.fgt_port3.id }
output "fgt_port4_subnet_id" { value = ibm_is_subnet.fgt_port4.id }
