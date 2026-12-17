variable "budget_limit_usd" {
  type = number
}

variable "connect_functions" {
  type = map(object({ arn = string, function_name = string }))
}

variable "connect_instance_alias" {
  type = string
}

variable "connect_log_groups" {
  type = map(object({ name = string }))
}

variable "create_budget" {
  type = bool
}

variable "embedding_function" {
  type = object({ arn = string, function_name = string })
}

variable "embedding_log_group" {
  type = object({ name = string })
}

variable "lambda_names" {
  type = set(string)
}

variable "lex_log_group" {
  type = object({ name = string })
}

variable "notification_email" {
  type = string
}

variable "prefix" {
  type = string
}

variable "region" {
  type = string
}

variable "runtime" {
  type = object({ agent_runtime_arn = string, agent_runtime_id = string })
}

variable "tools_function" {
  type = object({ arn = string, function_name = string })
}

variable "turn_cost_alarm_threshold_usd" {
  type = number
}
