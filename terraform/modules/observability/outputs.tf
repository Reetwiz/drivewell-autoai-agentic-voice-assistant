output "runtime_log_group" {
  value = local.runtime_log_group
}

output "connect_log_group" {
  value = local.connect_log_group
}

output "dashboard_name" {
  value = aws_cloudwatch_dashboard.autoai.dashboard_name
}

output "sns_topic_arn" {
  value = aws_sns_topic.alerts.arn
}
