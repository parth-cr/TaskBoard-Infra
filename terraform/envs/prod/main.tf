terraform {
  required_version = ">= 1.10"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.75"
    }
  }
  # Bucket and region come from backend.hcl (see backend.hcl.example)
  backend "s3" {
    key          = "prod/terraform.tfstate"
    encrypt      = true
    use_lockfile = true
  }
}

provider "aws" {
  region = var.region
  default_tags {
    tags = {
      Project     = "taskboard"
      Environment = "prod"
      ManagedBy   = "terraform"
    }
  }
}

variable "region" {
  type    = string
  default = "ap-south-1"
}

variable "certificate_arn" {
  type        = string
  default     = null
  description = "ACM certificate ARN for HTTPS."
}

module "stack" {
  source          = "../../modules/stack"
  environment     = "prod"
  certificate_arn = var.certificate_arn

  vpc_cidr                 = "10.1.0.0/16"
  enable_nat_gateway       = true
  instance_type            = "t3.small"
  min_size                 = 2
  max_size                 = 4
  db_instance_class        = "db.t4g.small"
  db_multi_az              = true
  db_backup_retention_days = 7
  protect_db               = true
}

output "url" {
  value = module.stack.url
}

output "db_address" {
  value = module.stack.db_address
}

output "db_secret_arn" {
  value = module.stack.db_secret_arn
}

output "ansible_bucket" {
  value = module.stack.ansible_bucket
}
