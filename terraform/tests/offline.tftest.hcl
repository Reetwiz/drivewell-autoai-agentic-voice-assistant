# Offline render test: no AWS credentials needed and nothing is created.
# Every provider is mocked so values that are "known after apply" in a real plan
# (ARNs in the contact flow / CloudFormation templates) become concrete and can be checked.
#   cd terraform && terraform test
mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012", arn = "arn:aws:iam::123456789012:user/test" }
  }
  mock_data "aws_partition" {
    defaults = { partition = "aws", dns_suffix = "amazonaws.com" }
  }
  mock_data "aws_region" {
    defaults = { region = "ap-southeast-1", name = "ap-southeast-1" }
  }
  mock_data "aws_availability_zones" {
    defaults = { names = ["ap-southeast-1a", "ap-southeast-1b", "ap-southeast-1c"] }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_resource "aws_lambda_function" {
    defaults = {
      arn        = "arn:aws:lambda:ap-southeast-1:123456789012:function:mock"
      invoke_arn = "arn:aws:apigateway:ap-southeast-1:lambda:path/2015-03-31/functions/arn:aws:lambda:ap-southeast-1:123456789012:function:mock/invocations"
    }
  }
  mock_resource "aws_sns_topic" {
    defaults = { arn = "arn:aws:sns:ap-southeast-1:123456789012:mock" }
  }
  mock_resource "aws_bedrock_guardrail" {
    defaults = { guardrail_arn = "arn:aws:bedrock:ap-southeast-1:123456789012:guardrail/abcdefghijkl", guardrail_id = "abcdefghijkl", version = "DRAFT" }
  }
  mock_resource "aws_bedrock_guardrail_version" {
    defaults = { version = "1" }
  }
  mock_resource "aws_cloudwatch_event_rule" {
    defaults = { arn = "arn:aws:events:ap-southeast-1:123456789012:rule/mock" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::123456789012:role/mock" }
  }
  mock_resource "aws_connect_instance" {
    defaults = { arn = "arn:aws:connect:ap-southeast-1:123456789012:instance/11111111-2222-3333-4444-555555555555", id = "11111111-2222-3333-4444-555555555555" }
  }
  mock_resource "aws_connect_queue" {
    defaults = { arn = "arn:aws:connect:ap-southeast-1:123456789012:instance/11111111-2222-3333-4444-555555555555/queue/66666666-7777-8888-9999-000000000000", queue_id = "66666666-7777-8888-9999-000000000000" }
  }
  mock_resource "aws_connect_phone_number" {
    defaults = { arn = "arn:aws:connect:ap-southeast-1:123456789012:phone-number/99999999-8888-7777-6666-555555555555", id = "99999999-8888-7777-6666-555555555555", phone_number = "+12025550100" }
  }
  mock_resource "aws_connect_hours_of_operation" {
    defaults = { arn = "arn:aws:connect:ap-southeast-1:123456789012:instance/11111111-2222-3333-4444-555555555555/operating-hours/aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee", hours_of_operation_id = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee" }
  }
  mock_resource "aws_cloudformation_stack" {
    defaults = {
      outputs = {
        BotId                   = "ABCDEFGHIJ"
        BotVersion              = "1"
        BotAliasId              = "KLMNOPQRST"
        BotAliasArn             = "arn:aws:lex:ap-southeast-1:123456789012:bot-alias/ABCDEFGHIJ/KLMNOPQRST"
        CasesDomainId           = "cccccccc-dddd-eeee-ffff-000000000000"
        CasesDomainArn          = "arn:aws:cases:ap-southeast-1:123456789012:domain/cccccccc-dddd-eeee-ffff-000000000000"
        TemplateId              = "tttttttt-dddd-eeee-ffff-000000000000"
        ProfilesDomainName      = "amazon-connect-reetwiz-drivewell"
        FieldCustomerNameId     = "f1"
        FieldIntentId           = "f2"
        FieldEscalationReasonId = "f3"
        FieldEscalationTypeId   = "f4"
        FieldCustomerPhoneId    = "f5"
      }
    }
  }
}
mock_provider "random" {}
mock_provider "archive" {}
mock_provider "time" {}


variables {
  notification_email       = "test@example.com"
  build_images             = false
  existing_cases_domain_id = null
}

run "render" {
  command = apply

  assert {
    condition     = can(jsondecode(module.contact_center.contact_flow.content))
    error_message = "Contact flow content is not valid JSON."
  }
  assert {
    condition     = length(jsondecode(module.contact_center.lex_template_body).Resources) > 0
    error_message = "Lex CloudFormation template has no resources."
  }
  assert {
    condition     = length(jsondecode(module.contact_center.cases_template_body).Resources) > 0
    error_message = "Cases CloudFormation template has no resources."
  }
  assert {
    condition     = module.contact_center.connect_functions["lex_bridge"].environment[0].variables.AGENT_RUNTIME_ARN == output.agent_runtime_arn
    error_message = "The contact-center bridge must invoke the agent module's runtime."
  }
  assert {
    condition = alltrue([
      for a in jsondecode(module.contact_center.contact_flow.content).Actions :
      alltrue([for t in try(a.Transitions.Conditions, []) : contains([for x in jsondecode(module.contact_center.contact_flow.content).Actions : x.Identifier], t.NextAction)])
    ])
    error_message = "A contact flow condition points at a missing action."
  }

}

run "existing_cases_domain" {
  command = apply

  variables {
    existing_cases_domain_id = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"
  }

  assert {
    condition = (
      jsondecode(module.contact_center.cases_template_body).Parameters.ExistingCasesDomainId.Default == var.existing_cases_domain_id &&
      jsondecode(module.contact_center.cases_template_body).Resources.CasesDomain.Condition == "CreateCasesDomain" &&
      jsondecode(module.contact_center.cases_template_body).Conditions.CreateCasesDomain["Fn::Equals"][1] == ""
    )
    error_message = "A supplied existing domain must suppress domain creation and stay outside stack deletion."
  }
  assert {
    condition     = jsondecode(module.contact_center.cases_template_body).Resources.CaseTemplate.Properties.DomainId["Fn::If"][2].Ref == "ExistingCasesDomainId"
    error_message = "The new escalation template must reference the explicitly supplied existing domain."
  }
}

run "phone_number_wiring" {
  command = apply

  assert {
    condition     = module.contact_center.instance.outbound_calls_enabled
    error_message = "Outbound calls must be enabled so the CCP can dial the test number."
  }
  assert {
    condition     = module.contact_center.phone_flow_associations[0].contact_flow_id == module.contact_center.contact_flow.contact_flow_id
    error_message = "The test number must route to the main flow."
  }
  assert {
    condition     = one(module.contact_center.general_queue.outbound_caller_config).outbound_caller_id_number_id == module.contact_center.phone_numbers[0].id
    error_message = "The outbound queue needs the claimed number as caller ID."
  }
  assert {
    condition     = one(module.contact_center.general_queue.outbound_caller_config).outbound_flow_id == module.contact_center.self_test_outbound[0].contact_flow_id
    error_message = "CCP self-dial calls must use the silent whisper rather than send the default recording notice into Lex."
  }
  assert {
    condition = alltrue([
      for action in jsondecode(module.contact_center.self_test_outbound[0].content).Actions :
      action.Type != "MessageParticipant"
    ])
    error_message = "The self-test outbound whisper must not inject speech into the inbound conversation."
  }
  assert {
    condition     = module.contact_center.connect_functions["session_init"].environment[0].variables.SELF_TEST_NUMBERS == "+12025550100"
    error_message = "session_init must treat the instance's own number as a test caller."
  }
}

run "no_phone_number" {
  command = apply

  variables {
    claim_phone_number = false
  }

  assert {
    condition     = length(module.contact_center.phone_numbers) == 0 && !module.contact_center.instance.outbound_calls_enabled
    error_message = "claim_phone_number = false must not claim a number or enable outbound calls."
  }
  assert {
    condition     = length(module.contact_center.general_queue.outbound_caller_config) == 0
    error_message = "No outbound caller config without a number."
  }
  assert {
    condition     = length(module.contact_center.self_test_outbound) == 0
    error_message = "Chat-only deployments must not provision the self-dial whisper."
  }
}
