# Layers 3-4: Amazon Bedrock AgentCore Runtime (AUTOAI reasoning loop) and AgentCore Gateway (MCP tools).

locals {
  # Tool catalogue exposed over MCP. "contact_id" (and "caller_phone" for verify_vehicle) are injected
  # by the agent code and hidden from the model, so traces can be correlated by contact ID.
  hidden_contact = { name = "contact_id", type = "string", required = false, description = "Amazon Connect contact ID (injected by the agent, used for log correlation)." }

  business_tools = [
    {
      name        = "verify_vehicle"
      description = "Verify a vehicle by its Singapore registration plate and confirm it belongs to the caller. Must succeed (verified=true) before any booking."
      properties = [
        { name = "plate", type = "string", required = true, description = "Vehicle registration plate as spoken, e.g. SKA1234B or 'S K A one two three four B'." },
        { name = "caller_phone", type = "string", required = false, description = "Caller phone number in E.164 format (injected by the agent)." },
      ]
    },
    {
      name        = "book_service"
      description = "Book a service appointment for a verified vehicle. Checks opening hours and bay capacity and returns an appointment ID."
      properties = [
        { name = "plate", type = "string", required = true, description = "Verified vehicle registration plate." },
        { name = "service", type = "string", required = true, description = "Service code or name, e.g. OIL_CHANGE, minor service, brake inspection." },
        { name = "date", type = "string", required = true, description = "Appointment date in YYYY-MM-DD (business local time)." },
        { name = "time", type = "string", required = true, description = "Start time, e.g. 09:30 or 2:00 PM (on the hour or half hour)." },
        { name = "notes", type = "string", required = false, description = "Optional notes from the caller about the vehicle issue." },
      ]
    },
    {
      name        = "cancel_service"
      description = "Cancel an upcoming booked appointment, by appointment ID or by plate (and optional date)."
      properties = [
        { name = "appointment_id", type = "string", required = false, description = "Appointment ID such as DW-A1001." },
        { name = "plate", type = "string", required = false, description = "Vehicle registration plate, if the appointment ID is not known." },
        { name = "date", type = "string", required = false, description = "Appointment date YYYY-MM-DD to pick between several bookings." },
      ]
    },
    {
      name        = "check_job_status"
      description = "Get the live status of a repair or service job by job ID or vehicle plate."
      properties = [
        { name = "job_id", type = "string", required = false, description = "Job ID such as J-5001." },
        { name = "plate", type = "string", required = false, description = "Vehicle registration plate." },
      ]
    },
    {
      name        = "get_service_quote"
      description = "Get the DriveWell Auto price (SGD, incl. GST) and duration for a service, optionally for a specific vehicle."
      properties = [
        { name = "service", type = "string", required = true, description = "Service code or name, e.g. major service, wheel alignment." },
        { name = "plate", type = "string", required = false, description = "Optional vehicle plate to tailor the quote (e.g. EV service)." },
      ]
    },
    {
      name        = "check_warranty"
      description = "Check the warranty status, expiry date and mileage limit of a vehicle."
      properties = [
        { name = "plate", type = "string", required = true, description = "Vehicle registration plate." },
      ]
    },
    {
      name        = "check_recall_status"
      description = "Check whether a vehicle has open or completed manufacturer safety recalls."
      properties = [
        { name = "plate", type = "string", required = true, description = "Vehicle registration plate." },
      ]
    },
    {
      name        = "log_call_outcome"
      description = "Record the outcome of the call (resolved, escalated, emergency) for reporting."
      properties = [
        { name = "outcome", type = "string", required = true, description = "Outcome such as resolved, escalated_to_human or emergency_escalation." },
        { name = "intent", type = "string", required = false, description = "Main caller intent." },
        { name = "summary", type = "string", required = false, description = "One-sentence call summary." },
        { name = "plate", type = "string", required = false, description = "Vehicle plate discussed, if any." },
        { name = "resolved", type = "string", required = false, description = "'true' or 'false'." },
      ]
    },
  ]

  kb_tools = [
    {
      name        = "search_policies"
      description = "Semantic search over DriveWell Auto policy documents (opening hours, service menu and pricing, warranty terms, maintenance schedule, recall process, safety and emergency procedures). Use for any policy or general question."
      properties = [
        { name = "query", type = "string", required = true, description = "The caller's question rephrased as a search query." },
        { name = "top_k", type = "integer", required = false, description = "Number of passages to return (1-5, default 3)." },
      ]
    },
  ]
}

# ------------------------------------------------------------------ IAM
data "aws_iam_policy_document" "agentcore_trust" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["bedrock-agentcore.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [var.account_id]
    }
    condition {
      test     = "ArnLike"
      variable = "aws:SourceArn"
      values   = ["arn:${var.partition}:bedrock-agentcore:${var.region}:${var.account_id}:*"]
    }
  }
}

resource "aws_iam_role" "runtime" {
  name               = "${var.prefix}-agentcore-runtime"
  assume_role_policy = data.aws_iam_policy_document.agentcore_trust.json
}

data "aws_iam_policy_document" "runtime" {
  statement {
    sid       = "EcrPull"
    actions   = ["ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer", "ecr:BatchCheckLayerAvailability"]
    resources = [var.agent_repository.arn]
  }
  statement {
    sid       = "EcrAuth"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }
  statement {
    sid       = "Logs"
    actions   = ["logs:CreateLogGroup", "logs:CreateLogStream", "logs:PutLogEvents", "logs:DescribeLogStreams"]
    resources = ["arn:${var.partition}:logs:${var.region}:${var.account_id}:log-group:/aws/bedrock-agentcore/runtimes/${var.runtime_name}-*"]
  }
  statement {
    sid       = "LogsDescribe"
    actions   = ["logs:DescribeLogGroups"]
    resources = ["arn:${var.partition}:logs:${var.region}:${var.account_id}:log-group:*"]
  }
  statement {
    sid       = "XRay"
    actions   = ["xray:PutTraceSegments", "xray:PutTelemetryRecords", "xray:GetSamplingRules", "xray:GetSamplingTargets"]
    resources = ["*"]
  }
  statement {
    sid       = "Metrics"
    actions   = ["cloudwatch:PutMetricData"]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "cloudwatch:namespace"
      values   = ["DriveWell/AUTOAI", "bedrock-agentcore"]
    }
  }
  statement {
    sid     = "InvokeModel"
    actions = ["bedrock:InvokeModel", "bedrock:InvokeModelWithResponseStream"]
    resources = [
      "arn:${var.partition}:bedrock:${var.region}:${var.account_id}:inference-profile/${var.bedrock_model_id}",
      "arn:${var.partition}:bedrock:*::foundation-model/${var.foundation_model_id}",
      # Global cross-region inference profiles route to a region-less foundation-model ARN.
      "arn:${var.partition}:bedrock:::foundation-model/${var.foundation_model_id}",
    ]
  }
  statement {
    sid       = "Guardrail"
    actions   = ["bedrock:ApplyGuardrail"]
    resources = [var.guardrail.guardrail_arn, "${var.guardrail.guardrail_arn}:*"]
  }
  statement {
    sid       = "Gateway"
    actions   = ["bedrock-agentcore:InvokeGateway"]
    resources = [aws_bedrockagentcore_gateway.tools.gateway_arn]
  }
  statement {
    sid       = "State"
    actions   = ["dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:UpdateItem"]
    resources = [var.tables["sessions"].arn, var.tables["call_metrics"].arn]
  }
  statement {
    sid     = "WorkloadIdentity"
    actions = ["bedrock-agentcore:GetWorkloadAccessToken", "bedrock-agentcore:GetWorkloadAccessTokenForJWT", "bedrock-agentcore:GetWorkloadAccessTokenForUserId"]
    resources = [
      "arn:${var.partition}:bedrock-agentcore:${var.region}:${var.account_id}:workload-identity-directory/default",
      "arn:${var.partition}:bedrock-agentcore:${var.region}:${var.account_id}:workload-identity-directory/default/workload-identity/*",
    ]
  }
}

resource "aws_iam_role_policy" "runtime" {
  name   = "autoai-runtime"
  role   = aws_iam_role.runtime.id
  policy = data.aws_iam_policy_document.runtime.json
}

resource "aws_iam_role" "gateway" {
  name               = "${var.prefix}-agentcore-gateway"
  assume_role_policy = data.aws_iam_policy_document.agentcore_trust.json
}

data "aws_iam_policy_document" "gateway" {
  statement {
    actions   = ["lambda:InvokeFunction"]
    resources = [var.tools_function.arn, var.embedding_function.arn]
  }
}

resource "aws_iam_role_policy" "gateway" {
  name   = "invoke-tool-lambdas"
  role   = aws_iam_role.gateway.id
  policy = data.aws_iam_policy_document.gateway.json
}

resource "time_sleep" "iam_gateway" {
  create_duration = "30s"
  triggers = {
    role   = aws_iam_role.gateway.arn
    policy = aws_iam_role_policy.gateway.policy
  }
}

# Separate wait for the runtime role: its policy references the gateway ARN, so it cannot gate the gateway.
resource "time_sleep" "iam_runtime" {
  create_duration = "30s"
  triggers = {
    role   = aws_iam_role.runtime.arn
    policy = aws_iam_role_policy.runtime.policy
  }
}

# ------------------------------------------------------------------ Gateway (MCP)
resource "aws_bedrockagentcore_gateway" "tools" {
  name            = "${var.prefix}-gateway"
  description     = "DriveWell AUTOAI MCP tool gateway (business tools + policy vector search)"
  role_arn        = aws_iam_role.gateway.arn
  authorizer_type = "AWS_IAM"
  protocol_type   = "MCP"
  exception_level = "DEBUG" # returns tool error details to the agent so it can recover or escalate

  depends_on = [time_sleep.iam_gateway]
}

resource "aws_bedrockagentcore_gateway_target" "tools" {
  name               = "tools"
  gateway_identifier = aws_bedrockagentcore_gateway.tools.gateway_id
  description        = "DriveWell business tools Lambda"

  credential_provider_configuration {
    gateway_iam_role {}
  }

  target_configuration {
    mcp {
      lambda {
        lambda_arn = var.tools_function.arn
        tool_schema {
          dynamic "inline_payload" {
            for_each = local.business_tools
            content {
              name        = inline_payload.value.name
              description = inline_payload.value.description
              input_schema {
                type = "object"
                dynamic "property" {
                  for_each = concat(inline_payload.value.properties, [local.hidden_contact])
                  content {
                    name        = property.value.name
                    type        = property.value.type
                    description = property.value.description
                    required    = property.value.required
                  }
                }
              }
            }
          }
        }
      }
    }
  }
}

resource "aws_bedrockagentcore_gateway_target" "kb" {
  name               = "kb"
  gateway_identifier = aws_bedrockagentcore_gateway.tools.gateway_id
  description        = "DriveWell policy vector search (embedding Lambda + Qdrant)"

  credential_provider_configuration {
    gateway_iam_role {}
  }

  target_configuration {
    mcp {
      lambda {
        lambda_arn = var.embedding_function.arn
        tool_schema {
          dynamic "inline_payload" {
            for_each = local.kb_tools
            content {
              name        = inline_payload.value.name
              description = inline_payload.value.description
              input_schema {
                type = "object"
                dynamic "property" {
                  for_each = concat(inline_payload.value.properties, [local.hidden_contact])
                  content {
                    name        = property.value.name
                    type        = property.value.type
                    description = property.value.description
                    required    = property.value.required
                  }
                }
              }
            }
          }
        }
      }
    }
  }

  # Gateway target create/update calls on the same gateway are serialised to avoid ConflictException.
  depends_on = [aws_bedrockagentcore_gateway_target.tools]
}

# ------------------------------------------------------------------ Runtime
resource "aws_bedrockagentcore_agent_runtime" "autoai" {
  agent_runtime_name = var.runtime_name
  description        = "DriveWell Auto AUTOAI voice agent (Claude Haiku 4.5 + Bedrock Guardrails + MCP tools)"
  role_arn           = aws_iam_role.runtime.arn

  agent_runtime_artifact {
    container_configuration {
      container_uri = var.agent_image_uri
    }
  }

  network_configuration {
    network_mode = "PUBLIC"
  }

  protocol_configuration {
    server_protocol = "HTTP"
  }

  lifecycle_configuration = [{
    idle_runtime_session_timeout = 900  # 15 min: longer than any call
    max_lifetime                 = 3600 # 1 h
  }]

  environment_variables = {
    MODEL_ID                    = var.bedrock_model_id
    GUARDRAIL_ID                = var.guardrail.guardrail_id
    GUARDRAIL_VERSION           = var.guardrail_version
    GATEWAY_URL                 = aws_bedrockagentcore_gateway.tools.gateway_url
    SESSIONS_TABLE              = var.tables["sessions"].name
    CALL_METRICS_TABLE          = var.tables["call_metrics"].name
    BUSINESS_UTC_OFFSET_MINUTES = tostring(var.business_utc_offset_minutes)
    PRICE_INPUT_PER_MTOK        = tostring(var.model_price_input_per_mtok)
    PRICE_OUTPUT_PER_MTOK       = tostring(var.model_price_output_per_mtok)
    DW_REGION                   = var.region
    METRIC_NAMESPACE            = "DriveWell/AUTOAI"
    AGENT_DEADLINE_SECONDS      = "17"
    IMAGE_TAG                   = var.agent_src_hash
  }

  depends_on = [
    time_sleep.iam_runtime,
    aws_bedrockagentcore_gateway_target.tools,
    aws_bedrockagentcore_gateway_target.kb,
  ]
}
