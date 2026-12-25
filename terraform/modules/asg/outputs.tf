output "security_group_id" {
  value = aws_security_group.app.id
}

output "subnet_ids" {
  value = aws_autoscaling_group.app.vpc_zone_identifier
}
