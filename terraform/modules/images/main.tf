# Container images: the AUTOAI agent (arm64, AgentCore Runtime) and the embedding model (x86_64, Lambda).
# The images are built and pushed during `terraform apply` by scripts/build_push_image.sh.
# This needs Docker and the same AWS credentials Terraform uses. `terraform plan` never builds anything.

resource "aws_ecr_repository" "agent" {
  name                 = "${var.prefix_lc}-agent"
  image_tag_mutability = "MUTABLE"
  force_delete         = true # lets `terraform destroy` remove the repo and its images

  image_scanning_configuration {
    scan_on_push = true
  }
}

resource "aws_ecr_repository" "embedding" {
  name                 = "${var.prefix_lc}-embedding"
  image_tag_mutability = "MUTABLE"
  force_delete         = true

  image_scanning_configuration {
    scan_on_push = true
  }
}

resource "aws_ecr_lifecycle_policy" "keep_recent" {
  for_each   = { agent = aws_ecr_repository.agent.name, embedding = aws_ecr_repository.embedding.name }
  repository = each.value
  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "Keep only the 3 most recent images (storage cost control)"
      selection    = { tagStatus = "any", countType = "imageCountMoreThan", countNumber = 3 }
      action       = { type = "expire" }
    }]
  })
}

resource "terraform_data" "agent_image" {
  count            = var.build_images ? 1 : 0
  triggers_replace = [local.agent_image_uri]

  provisioner "local-exec" {
    command     = "bash ${var.repo_root}/scripts/build_push_image.sh agent '${aws_ecr_repository.agent.repository_url}' '${var.agent_src_hash}' '${var.region}'"
    working_dir = var.repo_root
  }
}

resource "terraform_data" "embedding_image" {
  count            = var.build_images ? 1 : 0
  triggers_replace = [local.embedding_image_uri]

  provisioner "local-exec" {
    command     = "bash ${var.repo_root}/scripts/build_push_image.sh embedding '${aws_ecr_repository.embedding.repository_url}' '${var.embedding_src_hash}' '${var.region}'"
    working_dir = var.repo_root
  }
}

locals {
  agent_image_uri     = "${aws_ecr_repository.agent.repository_url}:${var.agent_src_hash}"
  embedding_image_uri = "${aws_ecr_repository.embedding.repository_url}:${var.embedding_src_hash}"
}
