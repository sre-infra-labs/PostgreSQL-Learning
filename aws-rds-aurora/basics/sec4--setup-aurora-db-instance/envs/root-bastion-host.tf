locals {
  ports_to_open = {
    "0.0.0.0/0" = {
      "postgres"  = "tcp/5432"
      "ssh"       = "tcp/22"
      "pgadmin"   = "tcp/8080"
      "rdp"       = "tcp/3389"
      "test"      = "tcp/8082"
    },
    "10.0.0.0/16" = {
      "mysql"     = "tcp/3306"

    }
  }

}

# Created by tf-module-configure-after-rebuild (envs/iam-pgbackrest-s3.tf). Looked up by name so
# this module does not need the other module's state. Apply that module first.
data "aws_iam_instance_profile" "profile" {
  # name = "pgbackrest-on-ec2-access-s3-profile"
  name = "ec2-admin-profile"
}

module "ec2" {
  source          = "../../modules/ec2"

  instance_name   = var.bastion_host_name
  ami             = var.bastion_host_ami
  instance_type   = var.bastion_host_instance_type
  ssh_key_name    = var.ssh_key_name
  vpc             = var.vpc
  vpc_subnet      = var.bastion_host_subnet_name
  # sgs             = ["postgres","ssh"]
  ports_to_open   = local.ports_to_open
  owner           = var.owner_email
  ansible_password = var.ansible_password
  iam_instance_profile = data.aws_iam_instance_profile.profile.name

  # The 2/2 status-check wait is AWS-only; floci instances are usable as soon as they start.
  wait_for_status_checks = !local.is_emulator_active
  # floci only: the apply fails if SSH on the new instance is not reachable.
  ssh_port_check         = local.is_emulator_active

  # user_data       = <<-EOF
  #   #!/bin/bash
  #   sudo yum install nginx -y
  #   sudo systemctl enable --now nginx
  # EOF
  # Changing this replaces the instance (user_data runs on first boot only).
  user_data        = local.is_emulator_active ? local.floci_user_data : null
}

# Point hosts.yml at the instance after apply.
# Runs only on create/replace; there is no destroy provisioner, so terraform destroy leaves hosts.yml alone.
# Uses the public IP when it is a real address (AWS), otherwise the private IP.
# floci reports public_ip as 127.0.0.1 (public_dns "localhost") for instances with a public IP,
# which is not reachable from the ansible host, so loopback addresses are skipped.
locals {
  ec2_public_ip   = module.ec2.ec2_details.public_ip
  ec2_private_ip  = module.ec2.ec2_details.private_ip
  has_public_ip   = local.ec2_public_ip != null && local.ec2_public_ip != "" && !startswith(local.ec2_public_ip, "127.")
  ansible_host_ip = local.has_public_ip ? local.ec2_public_ip : local.ec2_private_ip
}

resource "terraform_data" "update_ansible_hosts" {
  triggers_replace = [local.ansible_host_ip, local.is_emulator_active, data.aws_rds_cluster.this.endpoint, data.aws_rds_cluster.this.port, data.aws_rds_cluster.this.reader_endpoint, data.aws_rds_cluster.this.cluster_identifier, var.region]

  # Fail the apply when floci gave the instance a loopback public IP (see above).
  lifecycle {
    precondition {
      condition     = !startswith(local.ec2_public_ip == null ? "" : local.ec2_public_ip, "127.")
      error_message = "Rebuild floci using docker compose as public ip is getting incorrectly assigned."
    }
  }

  # Sets the instance IP, floci_active (true on floci, false on AWS), and the RDS endpoint and port
  # (as the API reports them) in hosts.yml.
  provisioner "local-exec" {
    command = <<-EOT
      sed -i -E 's/^([[:space:]]*ansible_host:).*/\1 ${local.ansible_host_ip}/' hosts.yml && \
      sed -i -E 's/^([[:space:]]*floci_active:).*/\1 ${local.is_emulator_active}/' hosts.yml && \
      sed -i -E 's/^([[:space:]]*ssh_command:.*@)[0-9.]+/\1${local.ansible_host_ip}/' hosts.yml && \
      sed -i -E 's/^([[:space:]]*psql_command:.*-h )[^ ]+ -p [0-9]+/\1${data.aws_rds_cluster.this.endpoint} -p ${data.aws_rds_cluster.this.port}/' hosts.yml && \
      sed -i -E 's/^([[:space:]]*aws_region:).*/\1 ${var.region}/' hosts.yml && \
      sed -i -E 's/^([[:space:]]*pg_cluster_id:).*/\1 ${data.aws_rds_cluster.this.cluster_identifier}/' hosts.yml && \
      sed -i -E 's/^([[:space:]]*pg_reader_host:).*/\1 ${data.aws_rds_cluster.this.reader_endpoint}/' hosts.yml
    EOT
  }
}

