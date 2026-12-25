# Runs against a fake AWS provider: no account, no credentials, no cost.
mock_provider "aws" {
  mock_data "aws_availability_zones" {
    defaults = { names = ["ap-south-1a", "ap-south-1b", "ap-south-1c"] }
  }
  mock_data "aws_ssm_parameter" {
    defaults = { insecure_value = "ami-12345678" }
  }
  mock_resource "aws_lb" {
    defaults = { arn = "arn:aws:elasticloadbalancing:ap-south-1:123456789012:loadbalancer/app/t/1" }
  }
  mock_resource "aws_lb_target_group" {
    defaults = { arn = "arn:aws:elasticloadbalancing:ap-south-1:123456789012:targetgroup/t/1" }
  }
  mock_resource "aws_iam_instance_profile" {
    defaults = { arn = "arn:aws:iam::123456789012:instance-profile/t" }
  }
  mock_resource "aws_launch_template" {
    defaults = { id = "lt-12345678", latest_version = 1 }
  }
  mock_resource "aws_db_instance" {
    defaults = { master_user_secret = [{ secret_arn = "arn:aws:secretsmanager:ap-south-1:123456789012:secret:t" }] }
  }
}

variables {
  environment              = "dev"
  vpc_cidr                 = "10.0.0.0/16"
  enable_nat_gateway       = false
  instance_type            = "t3.micro"
  min_size                 = 2
  max_size                 = 2
  db_instance_class        = "db.t4g.micro"
  db_multi_az              = false
  db_backup_retention_days = 1
  protect_db               = false
}

run "cheap_mode_has_no_nat_and_public_servers" {
  assert {
    condition     = length(module.vpc.nat_gateway_ids) == 0
    error_message = "dev must not create a paid NAT gateway"
  }
  assert {
    condition     = module.asg.subnet_ids == toset(module.vpc.public_subnet_ids)
    error_message = "without NAT the servers must be in public subnets"
  }
  assert {
    condition     = startswith(output.url, "http://")
    error_message = "no certificate means plain HTTP"
  }
}

run "production_mode_uses_private_servers_and_https" {
  variables {
    environment        = "prod"
    enable_nat_gateway = true
    protect_db         = true
    certificate_arn    = "arn:aws:acm:ap-south-1:123456789012:certificate/t"
  }
  assert {
    condition     = length(module.vpc.nat_gateway_ids) == 1
    error_message = "prod needs a NAT gateway"
  }
  assert {
    condition     = module.asg.subnet_ids == toset(module.vpc.private_subnet_ids)
    error_message = "prod servers must be in private subnets"
  }
  assert {
    condition     = startswith(output.url, "https://")
    error_message = "a certificate must switch the URL to HTTPS"
  }
}

run "rejects_unknown_environment" {
  command = plan
  variables {
    environment = "staging"
  }
  expect_failures = [var.environment]
}
