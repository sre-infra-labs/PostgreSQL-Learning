terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "3.9.1"
    }
  }

  # backend "s3" {
  #   bucket = "backups--ajaydwivedi"
  #   key = "tf-backups/sec4--setup-aurora-db-instance-aws.tfstate"
  #   region = "ap-south-1"
  #   use_lockfile = true
  #   encrypt = true
  # }

  backend "s3" {
    bucket                      = "backups--ajaydwivedi"
    key                         = "tf-backups/sec4--setup-aurora-db-instance-aws.tfstate"
    region                      = "ap-south-1"
    access_key                  = "test"
    secret_key                  = "test"
    skip_credentials_validation = true
    skip_metadata_api_check     = true
    skip_requesting_account_id  = true
    skip_region_validation      = true
    use_path_style              = true
    use_lockfile                = true
    encrypt                     = true

    endpoints = {
      s3       = "http://localhost:4566"
      sts      = "http://localhost:4566"
      iam      = "http://localhost:4566"
      dynamodb = "http://localhost:4566"
    }
  }
}

provider "aws" {
  region     = "ap-south-1"

  default_tags {
    tags = {
      Owner = var.owner_email
    }
  }
}

