output "fault_injection" {
  value = { name = aws_ssm_parameter.fault_injection.name, arn = aws_ssm_parameter.fault_injection.arn }
}

output "qdrant_parameter" {
  value = { name = aws_ssm_parameter.qdrant_api_key.name, arn = aws_ssm_parameter.qdrant_api_key.arn }
}

output "connect_admin_parameter_name" {
  value = aws_ssm_parameter.connect_admin_password.name
}

output "connect_advisor_parameter_name" {
  value = aws_ssm_parameter.connect_advisor_password.name
}

output "connect_admin_password" {
  value     = random_password.connect_admin.result
  sensitive = true
}

output "connect_advisor_password" {
  value     = random_password.connect_advisor.result
  sensitive = true
}

output "qdrant_api_key" {
  value     = random_password.qdrant_api_key.result
  sensitive = true
}
