output "guardrail" {
  value = { guardrail_arn = aws_bedrock_guardrail.autoai.guardrail_arn, guardrail_id = aws_bedrock_guardrail.autoai.guardrail_id }
}

output "version" {
  value = aws_bedrock_guardrail_version.autoai.version
}
