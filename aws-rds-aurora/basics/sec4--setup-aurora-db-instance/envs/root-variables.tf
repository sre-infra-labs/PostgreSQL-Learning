variable "endpoint" {
  type    = string
  default = "http://localhost:4566"
}

variable "region" {
  description = "The AWS region to deploy resources in"
  type        = string
  default     = "ap-south-1"
}

variable "vpc" {
  description = "The VPC to use for resource creation"
  type = string
  default = "my-vpc"
}

variable "owner_email" {
  description = "Email id of resource owner"
  type = string
  default = "ajay.dwivedi2007@gmail.com"
}

variable "s3_bucket" {
  description = "global s3 bucket to keep objects"
  type = string
  default = "backups--ajaydwivedi"
}

variable "ssh_key_name" {
  description = "s3 ssh key-pair name"
  type = string
  default = "ssh-key"
}

variable "template_name" {
  type    = string
  default = "rdsa-postgresql"
}

variable "db_subnet_group" {
  description = "Name of the existing DB subnet group"
  type        = string
  default     = "private-subnets"
}

variable "vpc_security_group_name" {
  description = "Security group name for the DB cluster instances"
  type        = string
  default     = "postgres-vpc"
}

variable "db_master_username" {
  type    = string
  default = "master"
}

variable "db_master_password" {
  description = "Master user password. Set with TF_VAR_db_master_password, not in a file."
  type        = string
  sensitive   = true
}

variable "database_name" {
  description = "User database name to be created."
  type        = string
  default     = "labdb"
}

variable "db_engine_version" {
  type    = string
  default = "17.9"
}

variable "db_instance_class" {
  type    = string
  default = "db.t3.medium"
  validation {
    condition     = contains(["db.t3.medium", "db.t4g.medium", "db.r6g.large", "db.r6i.large", "db.r7g.large"], var.db_instance_class)
    error_message = "db_instance_class must be one of the allowed classes in the CloudFormation template."
  }
}

