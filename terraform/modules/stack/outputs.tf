output "url" {
  value = "${var.certificate_arn == null ? "http" : "https"}://${module.alb.dns_name}"
}

output "db_address" {
  value = module.rds.address
}

output "db_secret_arn" {
  value = module.rds.secret_arn
}

output "ansible_bucket" {
  value = aws_s3_bucket.ansible.id
}
