variable "region" {
  description = "AWS region for every resource."
  type        = string
  default     = "ap-southeast-1"

  validation {
    condition     = var.region == "ap-southeast-1"
    error_message = "DriveWell is assigned to Singapore only."
  }
}

variable "owner" {
  description = "Your name, in lower case. Resource names become <owner>-DriveWell-*."
  type        = string
  default     = "reetwiz"

  validation {
    condition     = var.owner == "reetwiz"
    error_message = "This deployment is reserved for owner reetwiz."
  }
}

variable "notification_email" {
  description = "Optional email for SNS and budget notifications. Without it, monitor alarms and budget in the consoles."
  type        = string
  default     = null

  validation {
    condition     = var.notification_email == null || can(regex("^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", var.notification_email))
    error_message = "notification_email must be a valid email address."
  }
}

variable "existing_cases_domain_id" {
  description = "Explicitly authorized existing Cases domain to reference without managing or deleting it. Null creates a dedicated domain."
  type        = string
  default     = null

  validation {
    condition     = var.existing_cases_domain_id == null ? true : can(regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$", var.existing_cases_domain_id))
    error_message = "existing_cases_domain_id must be null or a domain UUID in the assigned account and region."
  }
}

variable "connect_instance_alias" {
  description = "Amazon Connect instance alias. It must be globally unique and lowercase (it becomes https://<alias>.my.connect.aws)."
  type        = string
  default     = "reetwiz-drivewell"

  validation {
    condition     = can(regex("^[a-z0-9]([a-z0-9-]{0,60}[a-z0-9])?$", var.connect_instance_alias))
    error_message = "Use lowercase letters, digits and hyphens only (max 62 chars, no leading/trailing hyphen)."
  }
}

variable "connect_admin_username" {
  description = "Username of the Connect admin/agent user that answers escalated test calls."
  type        = string
  default     = "reetwiz-admin"
}

variable "connect_advisor_username" {
  description = "Second agent user (Agent profile). Log in with it in another browser profile to accept escalations while the admin is busy dialling the test number."
  type        = string
  default     = "reetwiz-advisor"
}

variable "business_time_zone" {
  description = "IANA time zone for Connect hours of operation. Must agree with business_utc_offset_minutes."
  type        = string
  default     = "Asia/Singapore"
}

variable "business_utc_offset_minutes" {
  description = "UTC offset of business_time_zone in minutes (Asia/Singapore = 480, no DST). The agent and tools use it for 'today' and opening-hour checks."
  type        = number
  default     = 480
}

variable "bedrock_model_id" {
  description = "Reasoning model. Claude Haiku 4.5 via the global cross-region inference profile (the assignment default)."
  type        = string
  default     = "global.anthropic.claude-haiku-4-5-20251001-v1:0"
}

variable "foundation_model_id" {
  description = "Foundation model behind the inference profile (used for IAM)."
  type        = string
  default     = "anthropic.claude-haiku-4-5-20251001-v1:0"
}

variable "model_price_input_per_mtok" {
  description = "USD per 1M input tokens, used for the per-call cost calculation."
  type        = number
  default     = 1.0
}

variable "model_price_output_per_mtok" {
  description = "USD per 1M output tokens, used for the per-call cost calculation."
  type        = number
  default     = 5.0
}

variable "polly_voice" {
  description = "Amazon Polly neural voice (the TTS model, separate from the reasoning model)."
  type        = string
  default     = "Joanna"
}

variable "claim_phone_number" {
  description = "Claim a phone number for test calls (dial it from the CCP softphone - no personal phone needed). Set false to skip (chat-only testing / fallback if the claim fails)."
  type        = bool
  default     = true
}

variable "phone_number_country_code" {
  description = "Country of the claimed number. US numbers need no documents and are callable by default from Singapore-region instances; SG numbers require company registration documents."
  type        = string
  default     = "US"

  validation {
    condition     = can(regex("^[A-Z]{2}$", var.phone_number_country_code))
    error_message = "Use an ISO 3166-1 alpha-2 country code, e.g. US."
  }
}

variable "phone_number_type" {
  description = "DID (cheapest per day) or TOLL_FREE."
  type        = string
  default     = "DID"

  validation {
    condition     = contains(["DID", "TOLL_FREE"], var.phone_number_type)
    error_message = "phone_number_type must be DID or TOLL_FREE."
  }
}

variable "demo_caller_phone" {
  description = "Phone number used to identify the caller when there is no caller ID, or when the call is dialled from this instance's own number (CCP self-dial test calls). Must exist in the seeded customers table."
  type        = string
  default     = "+6591234567"
}

variable "bay_capacity_per_slot" {
  description = "How many bookings can share one start time."
  type        = number
  default     = 2
}

variable "qdrant_version" {
  description = "Pinned Qdrant container image tag."
  type        = string
  default     = "v1.15.5"
}

variable "qdrant_instance_type" {
  description = "Assignment rule: t3.micro only."
  type        = string
  default     = "t3.micro"

  validation {
    condition     = var.qdrant_instance_type == "t3.micro"
    error_message = "The assignment requires the vector database to run on t3.micro."
  }
}

variable "vpc_cidr" {
  description = "CIDR of the small VPC for Qdrant and the embedding Lambda."
  type        = string
  default     = "10.42.0.0/16"
}

variable "budget_limit_usd" {
  description = "Monthly AWS Budget limit (the assignment hard cap is 30 USD)."
  type        = number
  default     = 30
}

variable "create_budget" {
  description = "Create an AWS Budget with email alerts. Set false if your account role cannot manage budgets."
  type        = bool
  default     = true
}

variable "turn_cost_alarm_threshold_usd" {
  description = "Alarm when one AUTOAI turn costs more than this (USD)."
  type        = number
  default     = 0.02
}

variable "log_retention_days" {
  description = "CloudWatch Logs retention."
  type        = number
  default     = 14
}

variable "build_images" {
  description = "Build and push the agent/embedding container images during apply. Only set false for offline tests (terraform test)."
  type        = bool
  default     = true
}

variable "account_id" {
  description = "AWS account the provider is allowed to change. The deploy scripts set it from DRIVEWELL_ACCOUNT_ID."
  type        = string
  default     = ""
}
