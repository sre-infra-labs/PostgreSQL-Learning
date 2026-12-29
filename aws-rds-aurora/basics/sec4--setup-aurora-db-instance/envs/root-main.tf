data "aws_vpc" "my_vpc" {
  tags = {
    Name = "my-vpc"
  }
}

data "aws_security_group" "default" {
  vpc_id = data.aws_vpc.my_vpc.id

  filter {
    name   = "group-name"
    values = ["default"]
  }
}

data "aws_security_group" "postgres" {
  vpc_id = data.aws_vpc.my_vpc.id

  tags = {
    Name = "postgres-all"
  }
}

resource "aws_rds_cluster" "this" {
  cluster_identifier      = "${var.template_name}-cluster"
  engine                  = "aurora-postgresql"
  engine_version          = var.db_engine_version
  port                    = 5432
  db_subnet_group_name    = var.db_subnet_group
  vpc_security_group_ids  = [data.aws_security_group.default.id, data.aws_security_group.postgres.id]
  backup_retention_period = 7
  master_username         = var.db_master_username
  master_password         = var.db_master_password
  database_name           = var.database_name
  storage_encrypted       = true
  skip_final_snapshot     = true # matches CloudFormation: no snapshot on delete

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

