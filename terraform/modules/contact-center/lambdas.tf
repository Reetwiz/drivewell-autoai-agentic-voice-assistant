# Zip-packaged Python Lambdas (arm64):
#   tools        - business tools behind the AgentCore Gateway (MCP)
#   lex_bridge   - Lex V2 fulfillment code hook -> AgentCore Runtime
#   session_init - Connect flow: caller lookup + personalised greeting
#   create_case  - Connect flow: creates an Amazon Connect Case before every human transfer
#
# Dependency note: Runtime -> Gateway -> tools Lambda. Roles and log groups are keyed by static names,
# and the tools Lambda is its own resource, so nothing that depends on the Runtime ends up in its graph.

locals {
  lambda_names = toset(["tools", "lex_bridge", "session_init", "create_case"])
  lambda_fn    = { for k in local.lambda_names : k => "${var.prefix}-${replace(k, "_", "-")}" }

  tools_env = {
    CUSTOMERS_TABLE             = var.tables["customers"].name
    VEHICLES_TABLE              = var.tables["vehicles"].name
    APPOINTMENTS_TABLE          = var.tables["appointments"].name
    JOBS_TABLE                  = var.tables["jobs"].name
    SERVICES_TABLE              = var.tables["services"].name
    RECALLS_TABLE               = var.tables["recalls"].name
    CALL_OUTCOMES_TABLE         = var.tables["call_outcomes"].name
    BUSINESS_UTC_OFFSET_MINUTES = tostring(var.business_utc_offset_minutes)
    BAY_CAPACITY_PER_SLOT       = tostring(var.bay_capacity_per_slot)
    FAULT_PARAM                 = var.fault_injection.name
    DW_COMPONENT                = "tools"
  }

  connect_lambdas = {
    lex_bridge = {
      description = "Lex V2 fulfillment code hook: emergency pre-check, then forwards the turn to the AgentCore runtime"
      timeout     = 28 # Lex V2 waits up to 30 s for a code hook
      env = {
        AGENT_RUNTIME_ARN       = var.runtime.agent_runtime_arn
        RUNTIME_TIMEOUT_SECONDS = "24"
        DW_COMPONENT            = "lex_bridge"
      }
    }
    session_init = {
      description = "Connect flow: caller lookup + personalised greeting"
      timeout     = 7 # the Connect flow allows up to 8 s
      env = {
        CUSTOMERS_TABLE          = var.tables["customers"].name
        DEMO_CALLER_PHONE        = var.demo_caller_phone
        SELF_TEST_NUMBERS        = join(",", aws_connect_phone_number.test[*].phone_number)
        AGENT_RUNTIME_ARN        = var.runtime.agent_runtime_arn
        GREETING_TIMEOUT_SECONDS = "5"
        DW_COMPONENT             = "session_init"
      }
    }
    create_case = {
      description = "Connect flow: creates an Amazon Connect Case before every human transfer"
      timeout     = 7
      env = {
        CASES_DOMAIN_ID         = aws_cloudformation_stack.cases.outputs["CasesDomainId"]
        CASES_TEMPLATE_ID       = aws_cloudformation_stack.cases.outputs["TemplateId"]
        FIELD_CUSTOMER_NAME     = aws_cloudformation_stack.cases.outputs["FieldCustomerNameId"]
        FIELD_INTENT            = aws_cloudformation_stack.cases.outputs["FieldIntentId"]
        FIELD_ESCALATION_REASON = aws_cloudformation_stack.cases.outputs["FieldEscalationReasonId"]
        FIELD_ESCALATION_TYPE   = aws_cloudformation_stack.cases.outputs["FieldEscalationTypeId"]
        FIELD_CUSTOMER_PHONE    = aws_cloudformation_stack.cases.outputs["FieldCustomerPhoneId"]
        DW_COMPONENT            = "create_case"
      }
    }
  }
}

data "archive_file" "lambda" {
  for_each    = local.lambda_names
  type        = "zip"
  output_path = "${var.repo_root}/terraform/.build/${each.key}.zip"

  source {
    content  = file("${var.repo_root}/lambdas/${each.key}/handler.py")
    filename = "handler.py"
  }
  source {
    content  = file("${var.repo_root}/lambdas/common/dw_common.py")
    filename = "dw_common.py"
  }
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

resource "aws_iam_role" "lambda" {
  for_each           = local.lambda_names
  name               = "${local.lambda_fn[each.key]}-lambda"
  assume_role_policy = data.aws_iam_policy_document.lambda_trust.json
}

resource "aws_iam_role_policy" "lambda_basic" {
  for_each = local.lambda_names
  role     = aws_iam_role.lambda[each.key].name
  name     = "write-own-log-streams"
  policy = jsonencode({ Version = "2012-10-17", Statement = [{
    Effect   = "Allow"
    Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    Resource = "${aws_cloudwatch_log_group.lambda[each.key].arn}:log-stream:*"
  }] })
}

resource "aws_iam_role_policy_attachment" "lambda_xray" {
  for_each   = local.lambda_names
  role       = aws_iam_role.lambda[each.key].name
  policy_arn = "arn:${var.partition}:iam::aws:policy/AWSXRayDaemonWriteAccess"
}

resource "aws_cloudwatch_log_group" "lambda" {
  for_each          = local.lambda_names
  name              = "/aws/lambda/${local.lambda_fn[each.key]}"
  retention_in_days = var.log_retention_days
}

# ----------------------------------------------------------------- tools Lambda
data "aws_iam_policy_document" "tools" {
  statement {
    sid     = "ReadReferenceData"
    actions = ["dynamodb:GetItem", "dynamodb:Query", "dynamodb:Scan"]
    resources = [
      var.tables["customers"].arn, var.tables["vehicles"].arn,
      var.tables["services"].arn, var.tables["recalls"].arn,
      var.tables["jobs"].arn, "${var.tables["jobs"].arn}/index/plate-index",
      var.tables["appointments"].arn, "${var.tables["appointments"].arn}/index/plate-index",
      "${var.tables["appointments"].arn}/index/slot-index",
    ]
  }
  statement {
    sid       = "WriteAppointments"
    actions   = ["dynamodb:PutItem", "dynamodb:UpdateItem"]
    resources = [var.tables["appointments"].arn]
  }
  statement {
    sid       = "WriteCallOutcomes"
    actions   = ["dynamodb:PutItem"]
    resources = [var.tables["call_outcomes"].arn]
  }
  statement {
    sid       = "ReadFaultSwitch"
    actions   = ["ssm:GetParameter"]
    resources = [var.fault_injection.arn]
  }
}

resource "aws_iam_role_policy" "tools" {
  name   = "least-privilege"
  role   = aws_iam_role.lambda["tools"].id
  policy = data.aws_iam_policy_document.tools.json
}

resource "time_sleep" "iam_tools" {
  create_duration = "20s"
  triggers = {
    role   = aws_iam_role.lambda["tools"].arn
    policy = aws_iam_role_policy.tools.id
    basic  = aws_iam_role_policy.lambda_basic["tools"].id
  }
}

resource "aws_lambda_function" "tools" {
  function_name    = local.lambda_fn["tools"]
  description      = "DriveWell AUTOAI business tools behind the AgentCore Gateway (MCP)"
  role             = aws_iam_role.lambda["tools"].arn
  runtime          = "python3.12"
  architectures    = ["arm64"]
  handler          = "handler.handler"
  filename         = data.archive_file.lambda["tools"].output_path
  source_code_hash = data.archive_file.lambda["tools"].output_base64sha256
  timeout          = 15
  memory_size      = 256

  environment {
    variables = local.tools_env
  }

  tracing_config {
    mode = "Active"
  }

  depends_on = [aws_cloudwatch_log_group.lambda, time_sleep.iam_tools]
}

# ----------------------------------------------------------- Connect / Lex Lambdas
data "aws_iam_policy_document" "invoke_runtime" {
  statement {
    actions = ["bedrock-agentcore:InvokeAgentRuntime"]
    resources = [
      var.runtime.agent_runtime_arn,
      "${var.runtime.agent_runtime_arn}/*",
    ]
  }
}

data "aws_iam_policy_document" "session_init" {
  source_policy_documents = [data.aws_iam_policy_document.invoke_runtime.json]
  statement {
    actions   = ["dynamodb:GetItem"]
    resources = [var.tables["customers"].arn]
  }
}

data "aws_iam_policy_document" "create_case" {
  statement {
    actions = ["cases:CreateCase", "cases:CreateRelatedItem", "cases:GetCase"]
    resources = [
      aws_cloudformation_stack.cases.outputs["CasesDomainArn"],
      "${aws_cloudformation_stack.cases.outputs["CasesDomainArn"]}/*",
    ]
  }
  statement {
    sid       = "LinkContact"
    actions   = ["connect:DescribeContact"]
    resources = ["${aws_connect_instance.this.arn}/contact/*"]
  }
}

locals {
  connect_lambda_policies = {
    lex_bridge   = data.aws_iam_policy_document.invoke_runtime.json
    session_init = data.aws_iam_policy_document.session_init.json
    create_case  = data.aws_iam_policy_document.create_case.json
  }
}

resource "aws_iam_role_policy" "connect_lambdas" {
  for_each = local.connect_lambdas
  name     = "least-privilege"
  role     = aws_iam_role.lambda[each.key].id
  policy   = local.connect_lambda_policies[each.key]
}

resource "time_sleep" "iam_connect_lambdas" {
  create_duration = "20s"
  triggers = {
    policies = join(",", [for p in aws_iam_role_policy.connect_lambdas : p.id])
  }
}

resource "aws_lambda_function" "connect" {
  for_each         = local.connect_lambdas
  function_name    = local.lambda_fn[each.key]
  description      = each.value.description
  role             = aws_iam_role.lambda[each.key].arn
  runtime          = "python3.12"
  architectures    = ["arm64"]
  handler          = "handler.handler"
  filename         = data.archive_file.lambda[each.key].output_path
  source_code_hash = data.archive_file.lambda[each.key].output_base64sha256
  timeout          = each.value.timeout
  memory_size      = 256

  environment {
    variables = each.value.env
  }

  tracing_config {
    mode = "Active"
  }

  depends_on = [aws_cloudwatch_log_group.lambda, aws_iam_role_policy.lambda_basic, time_sleep.iam_connect_lambdas]
}
