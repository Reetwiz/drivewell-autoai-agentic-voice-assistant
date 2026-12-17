# Fault-injection switch used in the evaluation:
#   "none"         -> normal
#   "<tool name>"  -> that tool raises an exception (Lambda Errors metric -> CloudWatch alarm)
#   "all"          -> every tool fails
# Toggle it with scripts/fault_inject.sh.
resource "aws_ssm_parameter" "fault_injection" {
  name        = "/${var.prefix}/fault-injection"
  description = "DriveWell AUTOAI tool fault-injection switch (none | <tool_name> | all)"
  type        = "String"
  value       = "none"

  lifecycle {
    ignore_changes = [value]
  }
}

resource "random_password" "connect_admin" {
  length      = 20
  special     = false
  min_upper   = 2
  min_lower   = 2
  min_numeric = 2
}

resource "aws_ssm_parameter" "connect_admin_password" {
  name        = "/${var.prefix}/connect-admin-password"
  description = "Password of the Connect admin user ${var.connect_admin_username}"
  type        = "SecureString"
  value       = random_password.connect_admin.result
}

resource "random_password" "connect_advisor" {
  length      = 20
  special     = false
  min_upper   = 2
  min_lower   = 2
  min_numeric = 2
}

resource "aws_ssm_parameter" "connect_advisor_password" {
  name        = "/${var.prefix}/connect-advisor-password"
  description = "Password of the Connect agent user ${var.connect_advisor_username}"
  type        = "SecureString"
  value       = random_password.connect_advisor.result
}

resource "random_password" "qdrant_api_key" {
  length  = 40
  special = false
}

resource "aws_ssm_parameter" "qdrant_api_key" {
  name        = "/${var.prefix}/qdrant-api-key"
  description = "API key of the self-hosted Qdrant vector DB"
  type        = "SecureString"
  value       = random_password.qdrant_api_key.result
}
