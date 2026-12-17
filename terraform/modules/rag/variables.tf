variable "embedding_image_uri" {
  type = string
}

variable "log_retention_days" {
  type = number
}

variable "partition" {
  type = string
}

variable "prefix" {
  type = string
}

variable "qdrant_api_key" {
  type      = string
  sensitive = true
}

variable "qdrant_instance_type" {
  type = string
}

variable "qdrant_parameter" {
  type = object({ name = string, arn = string })
}

variable "qdrant_version" {
  type = string
}

variable "region" {
  type = string
}

variable "vpc_cidr" {
  type = string
}
