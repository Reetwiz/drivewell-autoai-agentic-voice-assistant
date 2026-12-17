# Layer 6: self-hosted vector search.
#   Qdrant (open-source vector DB) on one EC2 t3.micro + an open-source embedding model
#   (BAAI/bge-small-en-v1.5) in a Lambda container image. No managed knowledge base and no
#   Bedrock/Titan embeddings are used.
#
# Networking: a small VPC (the account has no default VPC in this region) with two public subnets.
# The EC2 instance gets a public IP only for outbound access (docker pull, SSM). No inbound
# rule is open to the internet; port 6333 accepts traffic only from the embedding Lambda's
# security group. The VPC Lambda needs no internet access: the model is baked into the image.

data "aws_availability_zones" "available" {
  state = "available"
  filter {
    name   = "opt-in-status"
    values = ["opt-in-not-required"]
  }
}

data "aws_ssm_parameter" "al2023_ami" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}

resource "aws_vpc" "rag" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true
  tags                 = { Name = "${var.prefix}-vpc" }
}

resource "aws_internet_gateway" "rag" {
  vpc_id = aws_vpc.rag.id
  tags   = { Name = "${var.prefix}-igw" }
}

resource "aws_subnet" "public" {
  count                   = 2
  vpc_id                  = aws_vpc.rag.id
  cidr_block              = cidrsubnet(var.vpc_cidr, 8, count.index)
  availability_zone       = data.aws_availability_zones.available.names[count.index]
  map_public_ip_on_launch = false
  tags                    = { Name = "${var.prefix}-public-${count.index}" }
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.rag.id
  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.rag.id
  }
  tags = { Name = "${var.prefix}-public-rt" }
}

resource "aws_route_table_association" "public" {
  count          = 2
  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

resource "aws_security_group" "embedding_lambda" {
  name        = "${var.prefix}-embedding-lambda"
  description = "Embedding Lambda ENIs (egress only)"
  vpc_id      = aws_vpc.rag.id

  egress {
    description = "To Qdrant inside the VPC"
    from_port   = 6333
    to_port     = 6333
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }
  tags = { Name = "${var.prefix}-embedding-lambda" }
}

resource "aws_security_group" "qdrant" {
  name        = "${var.prefix}-qdrant"
  description = "Qdrant vector DB: 6333 from the embedding Lambda only"
  vpc_id      = aws_vpc.rag.id

  ingress {
    description     = "Qdrant REST from the embedding Lambda"
    from_port       = 6333
    to_port         = 6333
    protocol        = "tcp"
    security_groups = [aws_security_group.embedding_lambda.id]
  }

  egress {
    description = "Outbound for docker pull, OS packages and SSM"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
  tags = { Name = "${var.prefix}-qdrant" }
}

# ------------------------------------------------------------------ Qdrant EC2
data "aws_iam_policy_document" "ec2_trust" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "qdrant" {
  name               = "${var.prefix}-qdrant-ec2"
  assume_role_policy = data.aws_iam_policy_document.ec2_trust.json
}

resource "aws_iam_role_policy" "qdrant" {
  name = "read-qdrant-api-key"
  role = aws_iam_role.qdrant.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["ssm:GetParameter"]
      Resource = var.qdrant_parameter.arn
    }]
  })
}

resource "aws_iam_instance_profile" "qdrant" {
  name = "${var.prefix}-qdrant-ec2"
  role = aws_iam_role.qdrant.name
}

resource "time_sleep" "iam_qdrant" {
  create_duration = "15s"
  triggers = {
    profile = aws_iam_instance_profile.qdrant.arn
    policy  = aws_iam_role_policy.qdrant.policy
  }
}

resource "aws_instance" "qdrant" {
  ami                         = data.aws_ssm_parameter.al2023_ami.insecure_value
  instance_type               = var.qdrant_instance_type
  subnet_id                   = aws_subnet.public[0].id
  vpc_security_group_ids      = [aws_security_group.qdrant.id]
  associate_public_ip_address = true
  iam_instance_profile        = aws_iam_instance_profile.qdrant.name
  user_data_replace_on_change = true

  # t3 "standard" credits: no surplus-credit charges (unlimited mode can add cost).
  credit_specification {
    cpu_credits = "standard"
  }

  metadata_options {
    http_tokens                 = "required"
    http_endpoint               = "enabled"
    http_put_response_hop_limit = 2
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = 8
    encrypted             = true
    delete_on_termination = true
  }

  user_data = templatefile("${path.module}/templates/qdrant_user_data.sh.tftpl", {
    region         = var.region
    api_key_param  = var.qdrant_parameter.name
    qdrant_version = var.qdrant_version
  })

  tags = { Name = "${var.prefix}-qdrant" }

  lifecycle {
    ignore_changes = [ami] # a newer AL2023 AMI must not replace the running vector DB
  }

  depends_on = [time_sleep.iam_qdrant, aws_route_table_association.public]
}

# ------------------------------------------------------------------ embedding Lambda (container)
resource "aws_iam_role" "embedding" {
  name               = "${var.prefix}-embedding-lambda"
  assume_role_policy = data.aws_iam_policy_document.lambda_trust.json
}

resource "aws_iam_role_policy_attachment" "embedding_vpc" {
  role       = aws_iam_role.embedding.name
  policy_arn = "arn:${var.partition}:iam::aws:policy/service-role/AWSLambdaVPCAccessExecutionRole"
}

resource "aws_iam_role_policy_attachment" "embedding_xray" {
  role       = aws_iam_role.embedding.name
  policy_arn = "arn:${var.partition}:iam::aws:policy/AWSXRayDaemonWriteAccess"
}

resource "aws_cloudwatch_log_group" "embedding" {
  name              = "/aws/lambda/${var.prefix}-embedding"
  retention_in_days = var.log_retention_days
}

resource "time_sleep" "iam_embedding" {
  create_duration = "20s"
  triggers = {
    role = aws_iam_role.embedding.arn
    vpc  = aws_iam_role_policy_attachment.embedding_vpc.id
  }
}

resource "aws_lambda_function" "embedding" {
  function_name = "${var.prefix}-embedding"
  description   = "Open-source embedding model (bge-small-en-v1.5) + Qdrant semantic search for DriveWell policies"
  role          = aws_iam_role.embedding.arn
  package_type  = "Image"
  image_uri     = var.embedding_image_uri
  architectures = ["x86_64"]
  timeout       = 60
  memory_size   = 2048

  vpc_config {
    subnet_ids         = aws_subnet.public[*].id
    security_group_ids = [aws_security_group.embedding_lambda.id]
  }

  environment {
    variables = {
      QDRANT_URL        = "http://${aws_instance.qdrant.private_ip}:6333"
      QDRANT_API_KEY    = var.qdrant_api_key
      QDRANT_COLLECTION = "drivewell_policies"
      EMBED_MODEL       = "BAAI/bge-small-en-v1.5"
    }
  }

  tracing_config {
    mode = "Active"
  }

  depends_on = [
    aws_cloudwatch_log_group.embedding,
    time_sleep.iam_embedding,
    aws_iam_role_policy_attachment.embedding_xray,
  ]
}

# Keep-warm ping every 5 minutes so the first policy question of a call does not pay the model-load cold
# start. It never touches Qdrant. Cost is within the Lambda free tier (about 8,640 short invocations a month).
resource "aws_cloudwatch_event_rule" "embedding_warm" {
  name                = "${var.prefix}-embedding-warm"
  description         = "Keep the embedding Lambda warm"
  schedule_expression = "rate(5 minutes)"
}

resource "aws_cloudwatch_event_target" "embedding_warm" {
  rule  = aws_cloudwatch_event_rule.embedding_warm.name
  arn   = aws_lambda_function.embedding.arn
  input = jsonencode({ action = "warm" })
}

resource "aws_lambda_permission" "embedding_warm" {
  statement_id  = "AllowEventBridgeWarm"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.embedding.function_name
  principal     = "events.amazonaws.com"
  source_arn    = aws_cloudwatch_event_rule.embedding_warm.arn
}

data "aws_iam_policy_document" "lambda_trust" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}
