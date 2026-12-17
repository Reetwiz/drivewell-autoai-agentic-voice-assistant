provider "aws" {
  region              = var.region
  allowed_account_ids = var.account_id == "" ? [] : [var.account_id]

  default_tags {
    tags = {
      Project     = "DriveWell-Auto-AUTOAI"
      Owner       = var.owner
      Name        = local.prefix
      NamePrefix  = local.prefix
      ManagedBy   = "Terraform"
      Environment = "assignment"
    }
  }
}
