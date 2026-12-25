# The whole environment. dev and prod call this with different sizes, so they cannot drift apart.
locals {
  name = "taskboard-${var.environment}"
  tags = {
    Project     = "taskboard"
    Environment = var.environment
    ManagedBy   = "terraform"
  }
}

module "vpc" {
  source             = "../vpc"
  name               = local.name
  cidr               = var.vpc_cidr
  enable_nat_gateway = var.enable_nat_gateway
}

module "alb" {
  source          = "../alb"
  name            = local.name
  vpc_id          = module.vpc.vpc_id
  vpc_cidr        = var.vpc_cidr
  subnet_ids      = module.vpc.public_subnet_ids
  certificate_arn = var.certificate_arn
}

module "asg" {
  source = "../asg"
  name   = local.name
  tags   = local.tags
  vpc_id = module.vpc.vpc_id

  # Without a NAT gateway a private server has no internet, so the servers move to
  # the public subnets. The security group still only admits the ALB.
  subnet_ids       = var.enable_nat_gateway ? module.vpc.private_subnet_ids : module.vpc.public_subnet_ids
  assign_public_ip = !var.enable_nat_gateway

  alb_security_group_id = module.alb.security_group_id
  target_group_arn      = module.alb.target_group_arn
  instance_type         = var.instance_type
  min_size              = var.min_size
  max_size              = var.max_size

  # Servers need a route out before they boot, or SSM never registers
  depends_on = [module.vpc]
}

module "rds" {
  source                = "../rds"
  name                  = local.name
  vpc_id                = module.vpc.vpc_id
  subnet_ids            = module.vpc.private_subnet_ids
  app_security_group_id = module.asg.security_group_id
  instance_class        = var.db_instance_class
  multi_az              = var.db_multi_az
  backup_retention_days = var.db_backup_retention_days
  protect               = var.protect_db
}

# Ansible reaches servers through SSM instead of SSH; the plugin passes files via this bucket.
#trivy:ignore:AVD-AWS-0089
#trivy:ignore:AVD-AWS-0090
#trivy:ignore:AVD-AWS-0132
resource "aws_s3_bucket" "ansible" {
  bucket_prefix = "${local.name}-ansible-"
  force_destroy = true
}

resource "aws_s3_bucket_public_access_block" "ansible" {
  bucket                  = aws_s3_bucket.ansible.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_lifecycle_configuration" "ansible" {
  bucket = aws_s3_bucket.ansible.id
  rule {
    id     = "expire"
    status = "Enabled"
    filter {}
    expiration {
      days = 1
    }
  }
}
