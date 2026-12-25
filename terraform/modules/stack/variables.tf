variable "environment" {
  type = string
  validation {
    condition     = contains(["dev", "prod"], var.environment)
    error_message = "environment must be dev or prod."
  }
}

variable "vpc_cidr" {
  type = string
}

variable "enable_nat_gateway" {
  type        = bool
  description = "true: servers in private subnets behind a paid NAT gateway. false: public subnets, no NAT cost."
}

variable "certificate_arn" {
  type    = string
  default = null
}

variable "instance_type" {
  type = string
}

variable "min_size" {
  type = number
}

variable "max_size" {
  type = number
}

variable "db_instance_class" {
  type = string
}

variable "db_multi_az" {
  type = bool
}

variable "db_backup_retention_days" {
  type = number
}

variable "protect_db" {
  type = bool
}
