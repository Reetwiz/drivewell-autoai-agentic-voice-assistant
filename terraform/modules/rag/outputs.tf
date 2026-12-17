output "embedding_function" {
  value = { arn = aws_lambda_function.embedding.arn, function_name = aws_lambda_function.embedding.function_name }
}

output "embedding_log_group" {
  value = { name = aws_cloudwatch_log_group.embedding.name }
}

output "qdrant_instance_id" {
  value = aws_instance.qdrant.id
}

output "qdrant_private_ip" {
  value = aws_instance.qdrant.private_ip
}

output "embedding_warm_rule" {
  value = aws_cloudwatch_event_rule.embedding_warm.name
}
