# Reads the cluster back from the API, so outputs show the endpoint and port the platform reports
# (floci reports port 7001 for the cluster; AWS reports the configured 5432).
data "aws_rds_cluster" "this" {
  cluster_identifier = aws_rds_cluster.this.cluster_identifier
  depends_on         = [aws_rds_cluster_instance.primary]
}

data "aws_security_group" "db_existing" {
  vpc_id = data.aws_vpc.selected.id

  tags = {
    Name = var.db_sg_name
  }

  # filter {
  #   name   = "group-name"
  #   values = [var.db_sg_name]
  # }
}

resource "aws_rds_cluster" "this" {
  cluster_identifier      = "${var.template_name}-cluster"
  engine                  = "aurora-postgresql"
  engine_version          = var.db_engine_version
  port                    = 5432
  db_subnet_group_name    = var.db_subnet_group
  vpc_security_group_ids  = [data.aws_security_group.db_existing.id]
  backup_retention_period = 7
  master_username         = var.db_master_username
  master_password         = var.db_master_password
  database_name           = var.database_name
  storage_encrypted       = true
  skip_final_snapshot     = true # matches CloudFormation: no snapshot on delete

  # floci reports the cluster port as 7001 (its gateway port) and would reset it to 5432 on
  # every plan. The port is read back through data.aws_rds_cluster.this instead.
  lifecycle {
    ignore_changes = [port]
  }

  tags = {
    Name = "${var.template_name}-cluster"
  }
}

# Writer instance (always the first node)
resource "aws_rds_cluster_instance" "primary" {
  identifier          = "${var.template_name}-node-01"
  cluster_identifier  = aws_rds_cluster.this.id
  instance_class      = var.db_instance_class
  engine              = aws_rds_cluster.this.engine
  engine_version      = aws_rds_cluster.this.engine_version
  publicly_accessible = false

  tags = {
    Name = "${var.template_name}-node-01"
  }
}

