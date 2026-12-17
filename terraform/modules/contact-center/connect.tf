# Layer 1: Amazon Connect (telephony + IVR orchestration). Everything you clicked in the workshop
# console is created here as code.

resource "aws_connect_instance" "this" {
  instance_alias            = var.connect_instance_alias
  identity_management_type  = "CONNECT_MANAGED"
  inbound_calls_enabled     = true
  outbound_calls_enabled    = var.claim_phone_number # needed to dial the test number from the CCP
  contact_flow_logs_enabled = true                   # flow logs -> CloudWatch /aws/connect/<alias>
  contact_lens_enabled      = false                  # not required; avoids Contact Lens charges
}

# The Connect instance is usable a little after the API reports ACTIVE.
resource "time_sleep" "connect_ready" {
  create_duration = "60s"
  triggers = {
    instance = aws_connect_instance.this.id
  }
}

resource "aws_connect_hours_of_operation" "business" {
  instance_id = aws_connect_instance.this.id
  name        = "${var.prefix}-business-hours"
  description = "DriveWell Auto opening hours (Mon-Fri 07:30-18:00, Sat 08:00-16:00, Sun closed)"
  time_zone   = var.business_time_zone

  dynamic "config" {
    for_each = ["MONDAY", "TUESDAY", "WEDNESDAY", "THURSDAY", "FRIDAY"]
    content {
      day = config.value
      start_time {
        hours   = 7
        minutes = 30
      }
      end_time {
        hours   = 18
        minutes = 0
      }
    }
  }

  config {
    day = "SATURDAY"
    start_time {
      hours   = 8
      minutes = 0
    }
    end_time {
      hours   = 16
      minutes = 0
    }
  }

  depends_on = [time_sleep.connect_ready]
}

resource "aws_connect_hours_of_operation" "always" {
  instance_id = aws_connect_instance.this.id
  name        = "${var.prefix}-24x7"
  description = "24/7 hours for the emergency queue"
  time_zone   = var.business_time_zone

  dynamic "config" {
    for_each = ["MONDAY", "TUESDAY", "WEDNESDAY", "THURSDAY", "FRIDAY", "SATURDAY", "SUNDAY"]
    content {
      day = config.value
      start_time {
        hours   = 0
        minutes = 0
      }
      end_time {
        hours   = 0
        minutes = 0
      }
    }
  }

  depends_on = [time_sleep.connect_ready]
}

# ------------------------------------------------------------------ Test phone number
# Replaces the console "Channels -> Phone numbers -> Claim a number" click-through.
# Test calls are placed by dialling this number from the CCP softphone (outbound
# from the instance into its own number), so no personal phone is used.
resource "aws_connect_phone_number" "test" {
  count        = var.claim_phone_number ? 1 : 0
  target_arn   = aws_connect_instance.this.arn
  country_code = var.phone_number_country_code
  type         = var.phone_number_type
  description  = "${var.prefix} test number"

  depends_on = [time_sleep.connect_ready]
}

resource "aws_connect_phone_number_contact_flow_association" "test" {
  count           = var.claim_phone_number ? 1 : 0
  instance_id     = aws_connect_instance.this.id
  phone_number_id = aws_connect_phone_number.test[0].id
  contact_flow_id = aws_connect_contact_flow.main.contact_flow_id
}

resource "aws_connect_contact_flow" "self_test_outbound" {
  count       = var.claim_phone_number ? 1 : 0
  instance_id = aws_connect_instance.this.id
  name        = "${var.prefix}-self-test-outbound"
  description = "Silent outbound whisper for CCP self-dial tests; avoids feeding the default recording notice into Lex."
  type        = "OUTBOUND_WHISPER"
  content = jsonencode({
    Version     = "2019-10-30"
    StartAction = "no-service-recording"
    Metadata    = { entryPointPosition = { x = 20, y = 20 } }
    Actions = [
      {
        Identifier  = "no-service-recording"
        Type        = "UpdateContactRecordingBehavior"
        Parameters  = { RecordingBehavior = { RecordedParticipants = [] } }
        Transitions = { NextAction = "end-whisper" }
      },
      {
        Identifier  = "end-whisper"
        Type        = "EndFlowExecution"
        Parameters  = {}
        Transitions = {}
      }
    ]
  })
}

resource "aws_connect_queue" "general" {
  instance_id           = aws_connect_instance.this.id
  name                  = "${var.prefix}-ServiceAdvisors"
  description           = "Standard escalations to DriveWell service advisors"
  hours_of_operation_id = aws_connect_hours_of_operation.business.hours_of_operation_id

  # Outbound calls from the CCP use this queue (routing profile default) and need a caller ID.
  dynamic "outbound_caller_config" {
    for_each = var.claim_phone_number ? [1] : []
    content {
      outbound_caller_id_name      = "DriveWell Auto"
      outbound_caller_id_number_id = aws_connect_phone_number.test[0].id
      outbound_flow_id             = aws_connect_contact_flow.self_test_outbound[0].contact_flow_id
    }
  }
}

resource "aws_connect_queue" "emergency" {
  instance_id           = aws_connect_instance.this.id
  name                  = "${var.prefix}-Emergency"
  description           = "Priority queue for safety emergencies (24/7)"
  hours_of_operation_id = aws_connect_hours_of_operation.always.hours_of_operation_id
}

resource "aws_connect_routing_profile" "advisors" {
  instance_id               = aws_connect_instance.this.id
  name                      = "${var.prefix}-advisors"
  description               = "Service advisors: emergency queue first, then standard escalations"
  default_outbound_queue_id = aws_connect_queue.general.queue_id

  media_concurrencies {
    channel     = "VOICE"
    concurrency = 1
  }

  queue_configs {
    channel  = "VOICE"
    delay    = 0
    priority = 1
    queue_id = aws_connect_queue.emergency.queue_id
  }

  queue_configs {
    channel  = "VOICE"
    delay    = 0
    priority = 2
    queue_id = aws_connect_queue.general.queue_id
  }
}

data "aws_connect_security_profile" "admin" {
  instance_id = aws_connect_instance.this.id
  name        = "Admin"
  depends_on  = [time_sleep.connect_ready]
}

data "aws_connect_security_profile" "agent" {
  instance_id = aws_connect_instance.this.id
  name        = "Agent"
  depends_on  = [time_sleep.connect_ready]
}

resource "aws_connect_user" "admin" {
  instance_id        = aws_connect_instance.this.id
  name               = var.connect_admin_username
  password           = var.connect_admin_password
  routing_profile_id = aws_connect_routing_profile.advisors.routing_profile_id
  security_profile_ids = [
    data.aws_connect_security_profile.admin.security_profile_id,
    data.aws_connect_security_profile.agent.security_profile_id,
  ]

  identity_info {
    first_name = title(var.owner)
    last_name  = "Advisor"
    email      = var.notification_email
  }

  phone_config {
    phone_type                    = "SOFT_PHONE"
    auto_accept                   = false
    after_contact_work_time_limit = 0
  }
}

resource "aws_connect_user" "advisor" {
  instance_id          = aws_connect_instance.this.id
  name                 = var.connect_advisor_username
  password             = var.connect_advisor_password
  routing_profile_id   = aws_connect_routing_profile.advisors.routing_profile_id
  security_profile_ids = [data.aws_connect_security_profile.agent.security_profile_id]

  identity_info {
    first_name = "Service"
    last_name  = "Advisor"
  }

  phone_config {
    phone_type                    = "SOFT_PHONE"
    auto_accept                   = false
    after_contact_work_time_limit = 0
  }
}

# ------------------------------------------------------------------ Lambda access for the flow
locals {
  flow_lambdas = {
    session_init = aws_lambda_function.connect["session_init"]
    create_case  = aws_lambda_function.connect["create_case"]
  }
}

resource "aws_connect_lambda_function_association" "flow" {
  for_each     = local.flow_lambdas
  instance_id  = aws_connect_instance.this.id
  function_arn = each.value.arn
}

resource "aws_lambda_permission" "connect" {
  for_each       = local.flow_lambdas
  statement_id   = "AllowConnectInvoke"
  action         = "lambda:InvokeFunction"
  function_name  = each.value.function_name
  principal      = "connect.amazonaws.com"
  source_account = var.account_id
  source_arn     = aws_connect_instance.this.arn
}

# ------------------------------------------------------------------ Contact flow
resource "aws_connect_contact_flow" "main" {
  instance_id = aws_connect_instance.this.id
  name        = "${var.prefix}-main-flow"
  description = "DriveWell AUTOAI inbound flow: hours check -> caller lookup + greeting -> Lex/AgentCore conversation -> case + transfer"
  type        = "CONTACT_FLOW"

  content = templatefile("${path.module}/templates/contact_flow.json.tftpl", {
    voice               = var.polly_voice
    business_hours_arn  = aws_connect_hours_of_operation.business.arn
    session_init_arn    = aws_lambda_function.connect["session_init"].arn
    create_case_arn     = aws_lambda_function.connect["create_case"].arn
    lex_alias_arn       = aws_cloudformation_stack.lex.outputs["BotAliasArn"]
    general_queue_arn   = aws_connect_queue.general.arn
    emergency_queue_arn = aws_connect_queue.emergency.arn
  })

  depends_on = [
    aws_connect_lambda_function_association.flow,
    aws_lambda_permission.connect,
    aws_cloudformation_stack.lex, # the stack also associates the bot with the instance
  ]
}
