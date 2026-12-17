output "tools_function" {
  value = { arn = aws_lambda_function.tools.arn, function_name = aws_lambda_function.tools.function_name }
}

output "connect_functions" {
  value = { for k, f in aws_lambda_function.connect : k => { arn = f.arn, function_name = f.function_name, environment = f.environment } }
}

output "connect_log_groups" {
  value = { for k, g in aws_cloudwatch_log_group.lambda : k => { name = g.name } }
}

output "lex_log_group" {
  value = { name = aws_cloudwatch_log_group.lex.name }
}

output "lambda_names" {
  value = local.lambda_names
}

output "instance" {
  value = { id = aws_connect_instance.this.id, arn = aws_connect_instance.this.arn, outbound_calls_enabled = aws_connect_instance.this.outbound_calls_enabled }
}

output "phone_numbers" {
  value = aws_connect_phone_number.test
}

output "contact_flow" {
  value = aws_connect_contact_flow.main
}

output "phone_flow_associations" {
  value = aws_connect_phone_number_contact_flow_association.test
}

output "general_queue" {
  value = aws_connect_queue.general
}

output "self_test_outbound" {
  value = aws_connect_contact_flow.self_test_outbound
}

output "lex_bot_id" {
  value = aws_cloudformation_stack.lex.outputs["BotId"]
}

output "lex_bot_alias_arn" {
  value = aws_cloudformation_stack.lex.outputs["BotAliasArn"]
}

output "cases_domain_id" {
  value = aws_cloudformation_stack.cases.outputs["CasesDomainId"]
}

output "lex_template_body" {
  value = aws_cloudformation_stack.lex.template_body
}

output "cases_template_body" {
  value = aws_cloudformation_stack.cases.template_body
}
