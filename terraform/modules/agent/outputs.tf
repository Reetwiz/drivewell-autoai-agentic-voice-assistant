output "runtime" {
  value = { agent_runtime_arn = aws_bedrockagentcore_agent_runtime.autoai.agent_runtime_arn, agent_runtime_id = aws_bedrockagentcore_agent_runtime.autoai.agent_runtime_id }
}

output "gateway_url" {
  value = aws_bedrockagentcore_gateway.tools.gateway_url
}
