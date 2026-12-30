output "db_cluster_id" {
  value = aws_rds_cluster.this.id
}

output "cluster_endpoint" {
  value = data.aws_rds_cluster.this.endpoint
}

output "reader_endpoint" {
  value = aws_rds_cluster.this.reader_endpoint
}

output "port" {
  value = data.aws_rds_cluster.this.port
}

output "database_name" {
  value = aws_rds_cluster.this.database_name
}

output "db_username" {
  value = aws_rds_cluster.this.master_username
}

output "caller_identity" {
  value = {
    account_id = data.aws_caller_identity.current.account_id
    arn        = data.aws_caller_identity.current.arn
    user_id    = data.aws_caller_identity.current.user_id
  }
}

output "ec2_details" {
  description = "Details of ec2 instance created."
  value = module.ec2.ec2_details
}

output "ssh_connection_to_bastion_host" {
  description = "ssh connection command"
  value = " ssh ${local.ssh_user}@${local.ansible_host_ip} -i ~/.ssh/${local.ssh_key_filename} "
}

output "psql_connection_to_postgres_from_within_bastion_host" {
  description = "psql command to connect to the rds/aurora cluster endpoint"
  value       = " PGPASSWORD=\"$TF_VAR_db_master_password\" psql -h ${data.aws_rds_cluster.this.endpoint} -p ${data.aws_rds_cluster.this.port} -U ${aws_rds_cluster.this.master_username} -d ${aws_rds_cluster.this.database_name}"
}



