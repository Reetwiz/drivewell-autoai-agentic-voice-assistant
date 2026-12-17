# State layer: Amazon DynamoDB, on-demand (pay per request, no idle cost).

locals {
  seed = jsondecode(file("${var.repo_root}/terraform/seed/seed_data.json"))

  # Attributes stored as DynamoDB numbers. Everything else is a string.
  seed_numeric_attrs = ["year", "mileage_km", "warranty_km_limit", "price_sgd", "duration_minutes", "year_from", "year_to"]

  seed_tables = {
    customers    = { key = "phone", items = local.seed.customers }
    vehicles     = { key = "plate", items = local.seed.vehicles }
    services     = { key = "service_code", items = local.seed.services }
    recalls      = { key = "recall_id", items = local.seed.recalls }
    jobs         = { key = "job_id", items = local.seed.jobs }
    appointments = { key = "appointment_id", items = local.seed.appointments }
  }

  seed_items = merge([
    for table, cfg in local.seed_tables : {
      for item in cfg.items : "${table}/${item[cfg.key]}" => {
        table = table
        item = jsonencode({
          for k, v in item : k => contains(local.seed_numeric_attrs, k) ? { N = tostring(v) } : { S = tostring(v) }
        })
      }
    }
  ]...)
}

resource "aws_dynamodb_table" "customers" {
  name         = "${var.prefix}-customers"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "phone"

  attribute {
    name = "phone"
    type = "S"
  }
}

resource "aws_dynamodb_table" "vehicles" {
  name         = "${var.prefix}-vehicles"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "plate"

  attribute {
    name = "plate"
    type = "S"
  }
}

resource "aws_dynamodb_table" "services" {
  name         = "${var.prefix}-services"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "service_code"

  attribute {
    name = "service_code"
    type = "S"
  }
}

resource "aws_dynamodb_table" "recalls" {
  name         = "${var.prefix}-recalls"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "recall_id"

  attribute {
    name = "recall_id"
    type = "S"
  }
}

resource "aws_dynamodb_table" "jobs" {
  name         = "${var.prefix}-jobs"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "job_id"

  attribute {
    name = "job_id"
    type = "S"
  }
  attribute {
    name = "plate"
    type = "S"
  }

  global_secondary_index {
    name            = "plate-index"
    projection_type = "ALL"
    key_schema {
      attribute_name = "plate"
      key_type       = "HASH"
    }
  }
}

resource "aws_dynamodb_table" "appointments" {
  name         = "${var.prefix}-appointments"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "appointment_id"

  attribute {
    name = "appointment_id"
    type = "S"
  }
  attribute {
    name = "plate"
    type = "S"
  }
  attribute {
    name = "slot"
    type = "S"
  }

  global_secondary_index {
    name            = "plate-index"
    projection_type = "ALL"
    key_schema {
      attribute_name = "plate"
      key_type       = "HASH"
    }
  }

  global_secondary_index {
    name            = "slot-index"
    projection_type = "ALL"
    key_schema {
      attribute_name = "slot"
      key_type       = "HASH"
    }
  }
}

resource "aws_dynamodb_table" "sessions" {
  name         = "${var.prefix}-sessions"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "session_id"

  attribute {
    name = "session_id"
    type = "S"
  }

  ttl {
    attribute_name = "expires_at"
    enabled        = true
  }
}

resource "aws_dynamodb_table" "call_outcomes" {
  name         = "${var.prefix}-call-outcomes"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "contact_id"
  range_key    = "logged_at"

  attribute {
    name = "contact_id"
    type = "S"
  }
  attribute {
    name = "logged_at"
    type = "S"
  }
}

resource "aws_dynamodb_table" "call_metrics" {
  name         = "${var.prefix}-call-metrics"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "contact_id"

  attribute {
    name = "contact_id"
    type = "S"
  }
}

locals {
  seed_table_names = {
    customers    = aws_dynamodb_table.customers.name
    vehicles     = aws_dynamodb_table.vehicles.name
    services     = aws_dynamodb_table.services.name
    recalls      = aws_dynamodb_table.recalls.name
    jobs         = aws_dynamodb_table.jobs.name
    appointments = aws_dynamodb_table.appointments.name
  }
}

resource "aws_dynamodb_table_item" "seed" {
  for_each = local.seed_items

  table_name = local.seed_table_names[each.value.table]
  hash_key   = local.seed_tables[each.value.table].key
  item       = each.value.item

  # Calls mutate demo data (e.g. a cancelled appointment). Don't let Terraform revert it.
  # Use scripts/reset_demo_data.sh to restore the seed state.
  lifecycle {
    ignore_changes = [item]
  }
}
