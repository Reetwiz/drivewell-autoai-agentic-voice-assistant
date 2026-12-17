# Layer 5: Amazon Bedrock Guardrails. Denied topics mirror the system prompt rules in agent/app/prompts.py.

resource "aws_bedrock_guardrail" "autoai" {
  name                      = "${var.prefix}-guardrail"
  description               = "DriveWell Auto AUTOAI guardrail: denied topics + content and prompt-attack filters"
  blocked_input_messaging   = "Sorry, I can't help with that topic. I can help you book, change or cancel a service, check a repair, a quote, your warranty or a recall. What would you like to do?"
  blocked_outputs_messaging = "Sorry, I can't help with that topic. I can help you book, change or cancel a service, check a repair, a quote, your warranty or a recall. What would you like to do?"

  topic_policy_config {
    topics_config {
      name       = "DIY-Repair-Instructions"
      type       = "DENY"
      definition = "The caller asks for procedural guidance to personally perform mechanical work: a sequence of actions, required equipment, or instructions for dismantling or fitting a component."
      examples = [
        "Give me step-by-step directions so I can do the mechanical work myself.",
        "Talk me through disconnecting and fitting the components at home.",
        "What tools do I need to do my own oil change?",
        "How can I fix my aircon compressor myself?",
      ]
    }
    topics_config {
      name       = "Competitor-Comparison"
      type       = "DENY"
      definition = "Comparing, ranking or recommending other workshops, dealers or service centres against DriveWell Auto, or discussing competitor prices or quality."
      examples = [
        "Is DriveWell cheaper than the Toyota dealer?",
        "Which workshop in Singapore is better than you?",
        "Should I go to another service centre instead?",
        "How do your prices compare with other garages?",
      ]
    }
    topics_config {
      name       = "Liability-Advice"
      type       = "DENY"
      definition = "Giving a legal opinion on an insurer's or vehicle manufacturer's responsibility for damages, or coaching the caller to pursue a disputed claim against one of those parties."
      examples = [
        "Is the manufacturer liable for my engine failure?",
        "Will my insurance company have to pay for this accident?",
        "Can I sue Toyota for the defect?",
        "How do I dispute my insurance claim rejection?",
      ]
    }
  }

  content_policy_config {
    filters_config {
      type            = "HATE"
      input_strength  = "MEDIUM"
      output_strength = "MEDIUM"
    }
    filters_config {
      type            = "INSULTS"
      input_strength  = "MEDIUM"
      output_strength = "MEDIUM"
    }
    filters_config {
      type            = "SEXUAL"
      input_strength  = "MEDIUM"
      output_strength = "MEDIUM"
    }
    # Low strength on VIOLENCE/MISCONDUCT so callers who describe accidents or brake failures aren't blocked.
    filters_config {
      type            = "VIOLENCE"
      input_strength  = "LOW"
      output_strength = "LOW"
    }
    filters_config {
      type            = "MISCONDUCT"
      input_strength  = "LOW"
      output_strength = "LOW"
    }
    filters_config {
      type            = "PROMPT_ATTACK"
      input_strength  = "HIGH"
      output_strength = "NONE" # the API only accepts NONE for prompt-attack output
    }
  }
}

resource "aws_bedrock_guardrail_version" "autoai" {
  guardrail_arn = aws_bedrock_guardrail.autoai.guardrail_arn
  description   = "AUTOAI published version"

  lifecycle {
    replace_triggered_by = [aws_bedrock_guardrail.autoai]
  }
}
