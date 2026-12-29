output "db_cluster_id" {
  value = aws_rds_cluster.this.id
}

output "cluster_endpoint" {
  value = aws_rds_cluster.this.endpoint
}

output "reader_endpoint" {
  value = aws_rds_cluster.this.reader_endpoint
}

output "port" {
  value = aws_rds_cluster.this.port
}

output "database_name" {
  value = aws_rds_cluster.this.database_name
}

output "db_username" {
  value = aws_rds_cluster.this.master_username
}

output "psql_command" {
  description = "psql command to connect to the cluster endpoint (prompts for the password)"
  value       = "psql -h ${aws_rds_cluster.this.endpoint} -p ${aws_rds_cluster.this.port} -U ${aws_rds_cluster.this.master_username} -d ${aws_rds_cluster.this.database_name}"
}

