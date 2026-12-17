variable "account_id" {
  type = string
}

variable "agent_image_uri" {
  type = string
}

variable "agent_repository" {
  type = object({ arn = string })
}

variable "agent_src_hash" {
  type = string
}

variable "bedrock_model_id" {
  type = string
}

variable "business_utc_offset_minutes" {
  type = number
}

variable "embedding_function" {
  type = object({ arn = string, function_name = string })
}

variable "foundation_model_id" {
  type = string
}

variable "guardrail" {
  type = object({ guardrail_arn = string, guardrail_id = string })
}

variable "guardrail_version" {
  type = string
}

variable "model_price_input_per_mtok" {
  type = number
}

variable "model_price_output_per_mtok" {
  type = number
}

variable "partition" {
  type = string
}

variable "prefix" {
  type = string
}

variable "region" {
  type = string
}

variable "runtime_name" {
  type = string
}

variable "tables" {
  type = map(object({ name = string, arn = string }))
}

variable "tools_function" {
  type = object({ arn = string, function_name = string })
}
