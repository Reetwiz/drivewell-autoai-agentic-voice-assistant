# Observability: alarms (SNS email), log metric filters, a dashboard and saved Logs Insights queries that
# trace one call end to end by Connect contact ID.

locals {
  metric_ns   = "DriveWell/AUTOAI"
  metric_dims = { Service = "AUTOAI" }

  runtime_log_group = "/aws/bedrock-agentcore/runtimes/${var.runtime.agent_runtime_id}-DEFAULT"
  connect_log_group = "/aws/connect/${var.connect_instance_alias}"

  # Only log groups Terraform creates. The runtime and Connect log groups are created lazily by those services;
  # scripts/trace_call.sh adds them at query time when they exist.
  managed_log_groups = concat(
    [for k in var.lambda_names : var.connect_log_groups[k].name],
    [var.embedding_log_group.name, var.lex_log_group.name]
  )
}

resource "aws_sns_topic" "alerts" {
  name = "${var.prefix}-alerts"
}

resource "aws_sns_topic_subscription" "email" {
  count     = var.notification_email == null ? 0 : 1
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.notification_email
}

# ---------------------------------------------------------------- log metric filters
resource "aws_cloudwatch_log_metric_filter" "runtime_error" {
  name           = "${var.prefix}-runtime-error"
  log_group_name = var.connect_log_groups["lex_bridge"].name
  pattern        = "{ $.event = \"runtime_error\" }"

  metric_transformation {
    name          = "AgentRuntimeErrors"
    namespace     = local.metric_ns
    value         = "1"
    default_value = "0"
    unit          = "Count"
  }
}

resource "aws_cloudwatch_log_metric_filter" "case_failed" {
  name           = "${var.prefix}-case-create-failed"
  log_group_name = var.connect_log_groups["create_case"].name
  pattern        = "{ $.event = \"case_create_failed\" }"

  metric_transformation {
    name          = "CaseCreateFailures"
    namespace     = local.metric_ns
    value         = "1"
    default_value = "0"
    unit          = "Count"
  }
}

resource "aws_cloudwatch_log_metric_filter" "emergency" {
  name           = "${var.prefix}-emergency-detected"
  log_group_name = var.connect_log_groups["lex_bridge"].name
  pattern        = "{ $.event = \"emergency_detected\" }"

  metric_transformation {
    name          = "EmergencyEscalations"
    namespace     = local.metric_ns
    value         = "1"
    default_value = "0"
    unit          = "Count"
  }
}

# ---------------------------------------------------------------- alarms
resource "aws_cloudwatch_metric_alarm" "tool_errors" {
  alarm_name          = "${var.prefix}-tool-lambda-errors"
  alarm_description   = "An AUTOAI MCP tool Lambda failed (also fired by the fault-injection test)."
  namespace           = "AWS/Lambda"
  metric_name         = "Errors"
  dimensions          = { FunctionName = var.tools_function.function_name }
  statistic           = "Sum"
  period              = 60
  evaluation_periods  = 1
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
  ok_actions          = [aws_sns_topic.alerts.arn]
}

resource "aws_cloudwatch_metric_alarm" "embedding_errors" {
  alarm_name          = "${var.prefix}-embedding-lambda-errors"
  alarm_description   = "Vector search failed (for example the Qdrant EC2 is stopped or unhealthy)."
  namespace           = "AWS/Lambda"
  metric_name         = "Errors"
  dimensions          = { FunctionName = var.embedding_function.function_name }
  statistic           = "Sum"
  period              = 60
  evaluation_periods  = 1
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
}

resource "aws_cloudwatch_metric_alarm" "runtime_errors" {
  alarm_name          = "${var.prefix}-agent-runtime-errors"
  alarm_description   = "The Lex bridge could not get an answer from the AgentCore Runtime (the caller was escalated)."
  namespace           = local.metric_ns
  metric_name         = "AgentRuntimeErrors"
  statistic           = "Sum"
  period              = 60
  evaluation_periods  = 1
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
}

resource "aws_cloudwatch_metric_alarm" "case_failures" {
  alarm_name          = "${var.prefix}-case-create-failures"
  alarm_description   = "Connect Case creation failed before a human transfer."
  namespace           = local.metric_ns
  metric_name         = "CaseCreateFailures"
  statistic           = "Sum"
  period              = 60
  evaluation_periods  = 1
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
}

resource "aws_cloudwatch_metric_alarm" "turn_cost" {
  alarm_name          = "${var.prefix}-turn-cost-high"
  alarm_description   = "One AUTOAI turn cost more than ${var.turn_cost_alarm_threshold_usd} USD in model tokens."
  namespace           = local.metric_ns
  metric_name         = "TurnCostUSD"
  dimensions          = local.metric_dims
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 1
  threshold           = var.turn_cost_alarm_threshold_usd
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
}

resource "aws_cloudwatch_metric_alarm" "turn_latency" {
  alarm_name          = "${var.prefix}-turn-latency-high"
  alarm_description   = "AUTOAI turns are slow (p90 over 12 s), so callers hear long silences."
  namespace           = local.metric_ns
  metric_name         = "TurnLatencyMs"
  dimensions          = local.metric_dims
  extended_statistic  = "p90"
  period              = 300
  evaluation_periods  = 1
  threshold           = 12000
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
}

# ---------------------------------------------------------------- dashboard
resource "aws_cloudwatch_dashboard" "autoai" {
  dashboard_name = "${var.prefix}-AUTOAI"
  dashboard_body = jsonencode({
    widgets = [
      {
        type = "metric", x = 0, y = 0, width = 12, height = 6
        properties = {
          title  = "Tokens per 5 min"
          region = var.region
          stat   = "Sum"
          period = 300
          metrics = [
            [local.metric_ns, "InputTokens", "Service", "AUTOAI"],
            [local.metric_ns, "OutputTokens", "Service", "AUTOAI"],
          ]
        }
      },
      {
        type = "metric", x = 12, y = 0, width = 12, height = 6
        properties = {
          title  = "Model cost (USD) per 5 min"
          region = var.region
          stat   = "Sum"
          period = 300
          metrics = [
            [local.metric_ns, "TurnCostUSD", "Service", "AUTOAI"],
          ]
        }
      },
      {
        type = "metric", x = 0, y = 6, width = 12, height = 6
        properties = {
          title  = "Turn latency (ms)"
          region = var.region
          period = 300
          metrics = [
            [local.metric_ns, "TurnLatencyMs", "Service", "AUTOAI", { stat = "p50" }],
            [local.metric_ns, "TurnLatencyMs", "Service", "AUTOAI", { stat = "p90" }],
            [local.metric_ns, "TurnLatencyMs", "Service", "AUTOAI", { stat = "Maximum" }],
          ]
        }
      },
      {
        type = "metric", x = 12, y = 6, width = 12, height = 6
        properties = {
          title  = "Guardrail blocks / emergencies / failures"
          region = var.region
          stat   = "Sum"
          period = 300
          metrics = [
            [local.metric_ns, "GuardrailBlocks", "Service", "AUTOAI"],
            [local.metric_ns, "EmergencyEscalations"],
            [local.metric_ns, "AgentRuntimeErrors"],
            [local.metric_ns, "CaseCreateFailures"],
          ]
        }
      },
      {
        type = "metric", x = 0, y = 12, width = 24, height = 6
        properties = {
          title  = "Lambda errors"
          region = var.region
          stat   = "Sum"
          period = 60
          metrics = concat(
            [["AWS/Lambda", "Errors", "FunctionName", var.tools_function.function_name]],
            [["AWS/Lambda", "Errors", "FunctionName", var.embedding_function.function_name]],
            [for k, f in var.connect_functions : ["AWS/Lambda", "Errors", "FunctionName", f.function_name]]
          )
        }
      },
      {
        type = "log", x = 0, y = 18, width = 24, height = 8
        properties = {
          title  = "Recent AUTOAI turns"
          region = var.region
          view   = "table"
          query  = "SOURCE '${local.runtime_log_group}' | fields @timestamp, contact_id, tool, message, input_tokens, output_tokens, turn_cost_usd, latency_ms | filter event = 'turn_end' | sort @timestamp desc | limit 50"
        }
      },
    ]
  })
}

# ---------------------------------------------------------------- saved Logs Insights queries
resource "aws_cloudwatch_query_definition" "trace_call" {
  name            = "${var.prefix}/trace-call-by-contact-id"
  log_group_names = local.managed_log_groups
  query_string    = <<-EOT
    # Replace REPLACE_CONTACT_ID with the Connect contact ID (Contact search or the CCP)
    fields @timestamp, @log, event, component, tool, lex_intent, text, transcript, message, error, latency_ms, @message
    | filter @message like "REPLACE_CONTACT_ID"
    | sort @timestamp asc
    | limit 500
  EOT
}

resource "aws_cloudwatch_query_definition" "call_cost" {
  name         = "${var.prefix}/token-cost-per-call"
  query_string = <<-EOT
    # Select the log group /aws/bedrock-agentcore/runtimes/<runtime-id>-DEFAULT (see `terraform output runtime_log_group`)
    filter event = "turn_end"
    | stats sum(input_tokens) as input_tokens, sum(output_tokens) as output_tokens, sum(turn_cost_usd) as cost_usd, count(*) as turns, avg(latency_ms) as avg_turn_ms by contact_id
    | sort cost_usd desc
  EOT
}

resource "aws_cloudwatch_query_definition" "tool_calls" {
  name            = "${var.prefix}/tool-calls-and-failures"
  log_group_names = [var.connect_log_groups["tools"].name, var.embedding_log_group.name]
  query_string    = <<-EOT
    filter event in ["tool_call", "tool_fault_injected", "search"]
    | fields @timestamp, contact_id, tool, ok, latency_ms, query, error
    | sort @timestamp desc
    | limit 200
  EOT
}

resource "aws_cloudwatch_query_definition" "escalations" {
  name            = "${var.prefix}/escalations-and-cases"
  log_group_names = [var.connect_log_groups["lex_bridge"].name, var.connect_log_groups["create_case"].name]
  query_string    = <<-EOT
    filter event in ["bridge_result", "emergency_detected", "runtime_error", "case_created", "case_create_failed"]
    | filter ispresent(case_id) or tool like /Escalate/ or event != "bridge_result"
    | fields @timestamp, event, contact_id, tool, escalation_type, intent, case_id, error
    | sort @timestamp desc
    | limit 200
  EOT
}

# Tagged assignment spend only; reconcile untagged usage separately.
resource "aws_budgets_budget" "monthly" {
  count        = var.create_budget ? 1 : 0
  name         = "${var.prefix}-monthly-cap"
  budget_type  = "COST"
  limit_amount = format("%.2f", var.budget_limit_usd)
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  cost_filter {
    name   = "TagKeyValue"
    values = ["user:Project$DriveWell-Auto-AUTOAI"]
  }

  dynamic "notification" {
    for_each = var.notification_email == null ? [] : [50, 80, 100]
    content {
      comparison_operator        = "GREATER_THAN"
      threshold                  = notification.value
      threshold_type             = "PERCENTAGE"
      notification_type          = "ACTUAL"
      subscriber_email_addresses = [var.notification_email]
    }
  }

  dynamic "notification" {
    for_each = var.notification_email == null ? [] : [1]
    content {
      comparison_operator        = "GREATER_THAN"
      threshold                  = 100
      threshold_type             = "PERCENTAGE"
      notification_type          = "FORECASTED"
      subscriber_email_addresses = [var.notification_email]
    }
  }
}
