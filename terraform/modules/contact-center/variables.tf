variable "account_id" {
  type = string
}

variable "bay_capacity_per_slot" {
  type = number
}

variable "business_time_zone" {
  type = string
}

variable "business_utc_offset_minutes" {
  type = number
}

variable "claim_phone_number" {
  type = bool
}

variable "connect_admin_password" {
  type      = string
  sensitive = true
}

variable "connect_admin_username" {
  type = string
}

variable "connect_advisor_password" {
  type      = string
  sensitive = true
}

variable "connect_advisor_username" {
  type = string
}

variable "connect_instance_alias" {
  type = string
}

variable "demo_caller_phone" {
  type = string
}

variable "fault_injection" {
  type = object({ name = string, arn = string })
}

variable "existing_cases_domain_id" {
  type = string
}

variable "region" {
  type = string
}

variable "log_retention_days" {
  type = number
}

variable "notification_email" {
  type = string
}

variable "owner" {
  type = string
}

variable "partition" {
  type = string
}

variable "phone_number_country_code" {
  type = string
}

variable "phone_number_type" {
  type = string
}

variable "polly_voice" {
  type = string
}

variable "prefix" {
  type = string
}

variable "repo_root" {
  type = string
}

variable "runtime" {
  type = object({ agent_runtime_arn = string, agent_runtime_id = string })
}

variable "tables" {
  type = map(object({ name = string, arn = string }))
}
