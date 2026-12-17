output "connect_instance_id" {
  value = module.contact_center.instance.id
}

output "connect_login_url" {
  description = "Amazon Connect admin website (log in with connect_admin_username + the password from SSM)."
  value       = "https://${var.connect_instance_alias}.my.connect.aws/"
}

output "connect_ccp_url" {
  description = "Contact Control Panel used to answer escalated calls."
  value       = "https://${var.connect_instance_alias}.my.connect.aws/ccp-v2/"
}

output "connect_admin_username" {
  value = var.connect_admin_username
}

output "connect_admin_password_command" {
  description = "Command that prints the Connect admin password."
  value       = "aws ssm get-parameter --region ${var.region} --name ${module.secrets.connect_admin_parameter_name} --with-decryption --query Parameter.Value --output text"
}

output "test_phone_number" {
  description = "Claimed test number (E.164). Dial it from the CCP softphone to place a test call."
  value       = try(module.contact_center.phone_numbers[0].phone_number, "not claimed (claim_phone_number = false)")
}

output "connect_advisor_username" {
  value = var.connect_advisor_username
}

output "connect_advisor_password_command" {
  description = "Command that prints the password of the second agent user (accepts escalations)."
  value       = "aws ssm get-parameter --region ${var.region} --name ${module.secrets.connect_advisor_parameter_name} --with-decryption --query Parameter.Value --output text"
}

output "contact_flow_name" {
  value = module.contact_center.contact_flow.name
}

output "contact_flow_id" {
  value = module.contact_center.contact_flow.contact_flow_id
}

output "lex_bot_id" {
  value = module.contact_center.lex_bot_id
}

output "lex_bot_alias_arn" {
  value = module.contact_center.lex_bot_alias_arn
}

output "agent_runtime_arn" {
  value = module.agent.runtime.agent_runtime_arn
}

output "runtime_log_group" {
  value = module.observability.runtime_log_group
}

output "connect_log_group" {
  value = module.observability.connect_log_group
}

output "gateway_url" {
  value = module.agent.gateway_url
}

output "guardrail_id" {
  value = module.guardrails.guardrail.guardrail_id
}

output "guardrail_version" {
  value = module.guardrails.version
}

output "cases_domain_id" {
  value = module.contact_center.cases_domain_id
}

output "qdrant_instance_id" {
  value = module.rag.qdrant_instance_id
}

output "embedding_warm_rule" {
  value = module.rag.embedding_warm_rule
}

output "qdrant_private_ip" {
  value = module.rag.qdrant_private_ip
}

output "lambda_names" {
  value = merge(
    { tools = module.contact_center.tools_function.function_name, embedding = module.rag.embedding_function.function_name },
    { for k, f in module.contact_center.connect_functions : k => f.function_name }
  )
}

output "dynamodb_tables" {
  value = {
    customers     = module.data.tables["customers"].name
    vehicles      = module.data.tables["vehicles"].name
    appointments  = module.data.tables["appointments"].name
    jobs          = module.data.tables["jobs"].name
    services      = module.data.tables["services"].name
    recalls       = module.data.tables["recalls"].name
    sessions      = module.data.tables["sessions"].name
    call_outcomes = module.data.tables["call_outcomes"].name
    call_metrics  = module.data.tables["call_metrics"].name
  }
}

output "fault_injection_parameter" {
  value = module.secrets.fault_injection.name
}

output "dashboard_url" {
  value = "https://${var.region}.console.aws.amazon.com/cloudwatch/home?region=${var.region}#dashboards/dashboard/${module.observability.dashboard_name}"
}

output "sns_topic_arn" {
  value = module.observability.sns_topic_arn
}
