module "data" {
  source    = "./modules/data"
  prefix    = local.prefix
  repo_root = local.repo_root
}

module "images" {
  source             = "./modules/images"
  agent_src_hash     = local.agent_src_hash
  build_images       = var.build_images
  embedding_src_hash = local.embedding_src_hash
  prefix_lc          = local.prefix_lc
  region             = local.region
  repo_root          = local.repo_root
}

module "secrets" {
  source                   = "./modules/secrets"
  connect_admin_username   = var.connect_admin_username
  connect_advisor_username = var.connect_advisor_username
  prefix                   = local.prefix
}

module "guardrails" {
  source = "./modules/guardrails"
  prefix = local.prefix
}

module "rag" {
  source               = "./modules/rag"
  embedding_image_uri  = module.images.embedding_image_uri
  log_retention_days   = var.log_retention_days
  partition            = local.partition
  prefix               = local.prefix
  qdrant_api_key       = module.secrets.qdrant_api_key
  qdrant_instance_type = var.qdrant_instance_type
  qdrant_parameter     = module.secrets.qdrant_parameter
  qdrant_version       = var.qdrant_version
  region               = local.region
  vpc_cidr             = var.vpc_cidr
}

module "agent" {
  source                      = "./modules/agent"
  account_id                  = local.account_id
  agent_image_uri             = module.images.agent_image_uri
  agent_repository            = module.images.agent_repository
  agent_src_hash              = local.agent_src_hash
  bedrock_model_id            = var.bedrock_model_id
  business_utc_offset_minutes = var.business_utc_offset_minutes
  embedding_function          = module.rag.embedding_function
  foundation_model_id         = var.foundation_model_id
  guardrail                   = module.guardrails.guardrail
  guardrail_version           = module.guardrails.version
  model_price_input_per_mtok  = var.model_price_input_per_mtok
  model_price_output_per_mtok = var.model_price_output_per_mtok
  partition                   = local.partition
  prefix                      = local.prefix
  region                      = local.region
  runtime_name                = local.runtime_name
  tables                      = module.data.tables
  tools_function              = module.contact_center.tools_function
}

module "contact_center" {
  source                      = "./modules/contact-center"
  account_id                  = local.account_id
  bay_capacity_per_slot       = var.bay_capacity_per_slot
  business_time_zone          = var.business_time_zone
  business_utc_offset_minutes = var.business_utc_offset_minutes
  claim_phone_number          = var.claim_phone_number
  connect_admin_password      = module.secrets.connect_admin_password
  connect_admin_username      = var.connect_admin_username
  connect_advisor_password    = module.secrets.connect_advisor_password
  connect_advisor_username    = var.connect_advisor_username
  connect_instance_alias      = var.connect_instance_alias
  demo_caller_phone           = var.demo_caller_phone
  existing_cases_domain_id    = var.existing_cases_domain_id
  fault_injection             = module.secrets.fault_injection
  log_retention_days          = var.log_retention_days
  notification_email          = var.notification_email
  owner                       = var.owner
  partition                   = local.partition
  phone_number_country_code   = var.phone_number_country_code
  phone_number_type           = var.phone_number_type
  polly_voice                 = var.polly_voice
  prefix                      = local.prefix
  repo_root                   = local.repo_root
  region                      = local.region
  runtime                     = module.agent.runtime
  tables                      = module.data.tables
}

module "observability" {
  source                        = "./modules/observability"
  budget_limit_usd              = var.budget_limit_usd
  connect_functions             = module.contact_center.connect_functions
  connect_instance_alias        = var.connect_instance_alias
  connect_log_groups            = module.contact_center.connect_log_groups
  create_budget                 = var.create_budget
  embedding_function            = module.rag.embedding_function
  embedding_log_group           = module.rag.embedding_log_group
  lambda_names                  = module.contact_center.lambda_names
  lex_log_group                 = module.contact_center.lex_log_group
  notification_email            = var.notification_email
  prefix                        = local.prefix
  region                        = local.region
  runtime                       = module.agent.runtime
  tools_function                = module.contact_center.tools_function
  turn_cost_alarm_threshold_usd = var.turn_cost_alarm_threshold_usd
}
