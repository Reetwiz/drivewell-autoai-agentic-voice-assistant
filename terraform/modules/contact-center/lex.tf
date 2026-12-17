# Layer 2: Amazon Lex V2 (speech-to-text + coarse intent detection).
# Every recognised utterance (and FallbackIntent) is fulfilled by the lex_bridge Lambda, which hands the
# raw transcript to the AgentCore Runtime.
#
# Why CloudFormation? The Terraform AWS provider has no resource for Lex V2 bot *versions*/*aliases* or the
# Connect <-> Lex association, so they are declared in one CloudFormation stack that Terraform owns
# (create, update and delete). It is still IaC, and deleting the stack removes everything in it.

locals {
  lex_bot_name = "${var.prefix}-AUTOAI"

  lex_intents = {
    BookService = {
      description = "Book or reschedule a service appointment"
      utterances = [
        "I want to book a service", "book an appointment", "I need to service my car",
        "can I schedule a service", "I would like to make a booking", "book my car in for a service",
        "I need an oil change appointment", "schedule a maintenance appointment",
        "I want to change my booking time", "can I bring my car in tomorrow",
      ]
    }
    CancelService = {
      description = "Cancel an existing appointment"
      utterances = [
        "cancel my appointment", "I want to cancel my booking", "please cancel my service",
        "I can't make my appointment", "cancel the booking for my car", "I need to cancel",
      ]
    }
    CheckJobStatus = {
      description = "Status of a vehicle currently in the workshop"
      utterances = [
        "is my car ready", "what is the status of my repair", "check my job status",
        "how is my car doing", "when will my car be ready", "can I collect my car",
      ]
    }
    GetServiceQuote = {
      description = "Price and duration of a service"
      utterances = [
        "how much is an oil change", "how much does a service cost", "I want a quote",
        "what is the price of a major service", "give me a quote for brake pads", "how much do you charge",
      ]
    }
    CheckWarranty = {
      description = "Warranty status of the caller's vehicle"
      utterances = [
        "is my car still under warranty", "check my warranty", "when does my warranty expire",
        "warranty status for my car",
      ]
    }
    CheckRecall = {
      description = "Manufacturer recall status of the caller's vehicle"
      utterances = [
        "does my car have a recall", "check for recalls", "is there a recall on my vehicle",
        "recall status",
      ]
    }
    PolicyQuestion = {
      description = "General or policy question answered from DriveWell documents"
      utterances = [
        "what are your opening hours", "where are you located", "what does the warranty cover",
        "how often should I service my car", "what payment methods do you accept",
        "do you service electric vehicles", "what is your cancellation policy", "are you open on Sunday",
      ]
    }
    SpeakToAgent = {
      description = "Caller asks for a human"
      utterances = [
        "speak to a person", "talk to an agent", "I want a human", "connect me to a service advisor",
        "representative", "operator", "let me talk to someone",
      ]
    }
    EmergencyEscalation = {
      description = "Vehicle safety emergency - always escalated to the emergency queue"
      utterances = [
        "my brakes failed", "I have been in an accident", "there is smoke coming from my car",
        "my car is on fire", "I smell fuel", "my car broke down on the expressway", "emergency",
        "my steering is not working",
      ]
    }
    EndCall = {
      description = "Caller is finished"
      utterances = [
        "goodbye", "that is all thank you", "bye", "no thanks that is everything", "I am done",
      ]
    }
  }

  lex_fulfillment = {
    Enabled = true
    FulfillmentUpdatesSpecification = {
      Active = true
      StartResponse = {
        DelayInSeconds = 3
        AllowInterrupt = false
        MessageGroups  = [{ Message = { PlainTextMessage = { Value = "One moment please." } } }]
      }
      TimeoutInSeconds = 30
      UpdateResponse = {
        FrequencyInSeconds = 15
        AllowInterrupt     = false
        MessageGroups      = [{ Message = { PlainTextMessage = { Value = "I'm still checking that for you." } } }]
      }
    }
  }

  lex_bot_properties = {
    Name                    = local.lex_bot_name
    Description             = "DriveWell Auto AUTOAI voice front end (STT + intent). Fulfilment is delegated to AgentCore."
    RoleArn                 = aws_iam_role.lex.arn
    DataPrivacy             = { ChildDirected = false }
    IdleSessionTTLInSeconds = 300
    AutoBuildBotLocales     = true
    BotLocales = [{
      LocaleId               = "en_US"
      Description            = "English"
      NluConfidenceThreshold = 0.40
      VoiceSettings          = { VoiceId = var.polly_voice, Engine = "neural" }
      Intents = concat(
        [for name, intent in local.lex_intents : {
          Name                = name
          Description         = intent.description
          SampleUtterances    = [for u in intent.utterances : { Utterance = u }]
          FulfillmentCodeHook = local.lex_fulfillment
        }],
        [{
          Name                  = "FallbackIntent"
          Description           = "Anything else (plates, dates, yes/no, free speech) - forwarded to AUTOAI"
          ParentIntentSignature = "AMAZON.FallbackIntent"
          FulfillmentCodeHook   = local.lex_fulfillment
        }]
      )
    }]
  }

  # A new BotVersion logical ID whenever the bot definition changes, so CloudFormation publishes a new version
  # and moves the alias to it.
  lex_version_logical_id = "BotVersion${substr(sha256(jsonencode(local.lex_bot_properties)), 0, 8)}"

  lex_template = {
    AWSTemplateFormatVersion = "2010-09-09"
    Description              = "${var.prefix} Lex V2 bot, version, alias and Amazon Connect association (managed by Terraform)"
    Resources = {
      Bot = {
        Type       = "AWS::Lex::Bot"
        Properties = local.lex_bot_properties
      }
      (local.lex_version_logical_id) = {
        Type = "AWS::Lex::BotVersion"
        Properties = {
          BotId       = { Ref = "Bot" }
          Description = "Published by Terraform"
          BotVersionLocaleSpecification = [{
            LocaleId                = "en_US"
            BotVersionLocaleDetails = { SourceBotVersion = "DRAFT" }
          }]
        }
      }
      BotAlias = {
        Type = "AWS::Lex::BotAlias"
        Properties = {
          BotAliasName = "live"
          Description  = "Alias used by the Connect flow"
          BotId        = { Ref = "Bot" }
          BotVersion   = { "Fn::GetAtt" = [local.lex_version_logical_id, "BotVersion"] }
          BotAliasLocaleSettings = [{
            LocaleId = "en_US"
            BotAliasLocaleSetting = {
              Enabled = true
              CodeHookSpecification = {
                LambdaCodeHook = {
                  CodeHookInterfaceVersion = "1.0"
                  LambdaArn                = aws_lambda_function.connect["lex_bridge"].arn
                }
              }
            }
          }]
          ConversationLogSettings = {
            TextLogSettings = [{
              Enabled = true
              Destination = {
                CloudWatch = {
                  CloudWatchLogGroupArn = aws_cloudwatch_log_group.lex.arn
                  LogPrefix             = "autoai"
                }
              }
            }]
          }
          SentimentAnalysisSettings = { DetectSentiment = false }
        }
      }
      ConnectLexAssociation = {
        Type = "AWS::Connect::IntegrationAssociation"
        Properties = {
          InstanceId      = aws_connect_instance.this.arn
          IntegrationType = "LEX_BOT"
          IntegrationArn  = { "Fn::GetAtt" = ["BotAlias", "Arn"] }
        }
      }
    }
    Outputs = {
      BotId       = { Value = { Ref = "Bot" } }
      BotVersion  = { Value = { "Fn::GetAtt" = [local.lex_version_logical_id, "BotVersion"] } }
      BotAliasId  = { Value = { "Fn::GetAtt" = ["BotAlias", "BotAliasId"] } }
      BotAliasArn = { Value = { "Fn::GetAtt" = ["BotAlias", "Arn"] } }
    }
  }
}

resource "aws_cloudwatch_log_group" "lex" {
  name              = "/aws/lex/${local.lex_bot_name}"
  retention_in_days = var.log_retention_days
}

data "aws_iam_policy_document" "lex_trust" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lexv2.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [var.account_id]
    }
  }
}

resource "aws_iam_role" "lex" {
  name               = "${var.prefix}-lex-bot"
  assume_role_policy = data.aws_iam_policy_document.lex_trust.json
}

resource "aws_iam_role_policy" "lex" {
  name = "polly-and-conversation-logs"
  role = aws_iam_role.lex.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Effect = "Allow", Action = ["polly:SynthesizeSpeech"], Resource = "*" },
      {
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "${aws_cloudwatch_log_group.lex.arn}:*"
      },
    ]
  })
}

resource "time_sleep" "iam_lex" {
  create_duration = "20s"
  triggers = {
    role   = aws_iam_role.lex.arn
    policy = aws_iam_role_policy.lex.policy
  }
}

resource "aws_cloudformation_stack" "lex" {
  name          = "${var.prefix}-lex"
  template_body = jsonencode(local.lex_template)
  on_failure    = "DELETE"

  timeouts {
    create = "30m"
    update = "30m"
    delete = "30m"
  }

  depends_on = [time_sleep.iam_lex, time_sleep.connect_ready]
}

resource "aws_lambda_permission" "lex_bridge" {
  statement_id  = "AllowLexAlias"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.connect["lex_bridge"].function_name
  principal     = "lexv2.amazonaws.com"
  source_arn    = aws_cloudformation_stack.lex.outputs["BotAliasArn"]
}
