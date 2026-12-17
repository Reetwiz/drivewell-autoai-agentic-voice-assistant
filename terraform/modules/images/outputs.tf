output "agent_repository" {
  value = { arn = aws_ecr_repository.agent.arn }
}

output "agent_image_uri" {
  value      = local.agent_image_uri
  depends_on = [terraform_data.agent_image]
}

output "embedding_image_uri" {
  value      = local.embedding_image_uri
  depends_on = [terraform_data.embedding_image]
}
