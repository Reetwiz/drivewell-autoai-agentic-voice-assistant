# Layer 7 (escalation): Amazon Connect Cases. Cases needs a Customer Profiles domain linked to the Connect
# instance, so both live in one CloudFormation stack. An explicitly supplied existing Cases domain stays
# outside this stack's lifecycle; only this deployment's fields, layout, template and association are managed.

locals {
  profiles_domain_name = "amazon-connect-${lower(var.owner)}-drivewell" # Connect's service-linked role requires the amazon-connect- prefix
  cases_domain_name    = "${var.prefix}-cases"
  cases_domain_id_ref = {
    "Fn::If" = ["CreateCasesDomain", { "Fn::GetAtt" = ["CasesDomain", "DomainId"] }, { Ref = "ExistingCasesDomainId" }]
  }
  cases_domain_arn_ref = {
    "Fn::If" = [
      "CreateCasesDomain",
      { "Fn::GetAtt" = ["CasesDomain", "DomainArn"] },
      { "Fn::Sub" = "arn:${var.partition}:cases:${var.region}:${var.account_id}:domain/$${ExistingCasesDomainId}" },
    ]
  }

  case_fields = {
    FieldCustomerName     = { name = "Customer name", description = "Caller name from the DriveWell customer record" }
    FieldIntent           = { name = "Caller intent", description = "What the caller wanted (AUTOAI intent)" }
    FieldEscalationReason = { name = "Escalation reason", description = "Why AUTOAI escalated the call" }
    FieldEscalationType   = { name = "Escalation type", description = "EMERGENCY or STANDARD" }
    FieldCustomerPhone    = { name = "Customer phone", description = "Caller phone number (E.164)" }
  }

  cases_template = {
    AWSTemplateFormatVersion = "2010-09-09"
    Description              = "${var.prefix} Customer Profiles + Amazon Connect Cases (managed by Terraform)"
    Parameters = {
      ExistingCasesDomainId = {
        Type    = "String"
        Default = var.existing_cases_domain_id == null ? "" : var.existing_cases_domain_id
      }
    }
    Conditions = {
      CreateCasesDomain = { "Fn::Equals" = [{ Ref = "ExistingCasesDomainId" }, ""] }
    }
    Resources = merge(
      {
        ProfilesDomain = {
          Type = "AWS::CustomerProfiles::Domain"
          Properties = {
            DomainName            = local.profiles_domain_name
            DefaultExpirationDays = 366
          }
        }
        CtrObjectType = {
          Type = "AWS::CustomerProfiles::ObjectType"
          Properties = {
            DomainName     = { Ref = "ProfilesDomain" }
            ObjectTypeName = "CTR"
            Description    = "Amazon Connect contact records"
            TemplateId     = "CTR-NoInferred"
          }
        }
        ProfilesConnectIntegration = {
          Type      = "AWS::CustomerProfiles::Integration"
          DependsOn = ["CtrObjectType"]
          Properties = {
            DomainName     = { Ref = "ProfilesDomain" }
            Uri            = aws_connect_instance.this.arn
            ObjectTypeName = "CTR"
          }
        }
        CasesDomain = {
          Type       = "AWS::Cases::Domain"
          Condition  = "CreateCasesDomain"
          Properties = { Name = local.cases_domain_name }
        }
        CaseLayout = {
          Type = "AWS::Cases::Layout"
          Properties = {
            DomainId = local.cases_domain_id_ref
            Name     = "${var.prefix}-escalation-layout"
            Content = {
              Basic = {
                TopPanel = {
                  Sections = [{
                    FieldGroup = {
                      Name = "AUTOAI escalation"
                      Fields = concat(
                        [{ Id = "summary" }],
                        [for k in keys(local.case_fields) : { Id = { "Fn::GetAtt" = [k, "FieldId"] } }]
                      )
                    }
                  }]
                }
                MoreInfo = {
                  Sections = [{
                    FieldGroup = {
                      Name = "Case details"
                      Fields = [
                        { Id = "reference_number" }, { Id = "assigned_queue" },
                        { Id = "assigned_user" }, { Id = "created_datetime" }, { Id = "last_updated_datetime" },
                      ]
                    }
                  }]
                }
              }
            }
          }
        }
        CaseTemplate = {
          Type = "AWS::Cases::Template"
          Properties = {
            DomainId            = local.cases_domain_id_ref
            Name                = "${var.prefix}-escalation"
            Description         = "Created by AUTOAI before every human transfer"
            Status              = "Active"
            LayoutConfiguration = { DefaultLayout = { "Fn::GetAtt" = ["CaseLayout", "LayoutId"] } }
            RequiredFields = [
              { FieldId = { "Fn::GetAtt" = ["FieldCustomerName", "FieldId"] } },
              { FieldId = { "Fn::GetAtt" = ["FieldIntent", "FieldId"] } },
              { FieldId = { "Fn::GetAtt" = ["FieldEscalationReason", "FieldId"] } },
            ]
          }
        }
        ConnectCasesAssociation = {
          Type      = "AWS::Connect::IntegrationAssociation"
          DependsOn = ["ProfilesConnectIntegration"]
          Properties = {
            InstanceId      = aws_connect_instance.this.arn
            IntegrationType = "CASES_DOMAIN"
            IntegrationArn  = local.cases_domain_arn_ref
          }
        }
      },
      {
        for k, f in local.case_fields : k => {
          Type = "AWS::Cases::Field"
          Properties = {
            DomainId    = local.cases_domain_id_ref
            Name        = "${var.prefix} ${f.name}"
            Type        = "Text"
            Description = f.description
          }
        }
      }
    )
    Outputs = merge(
      {
        CasesDomainId      = { Value = local.cases_domain_id_ref }
        CasesDomainArn     = { Value = local.cases_domain_arn_ref }
        TemplateId         = { Value = { "Fn::GetAtt" = ["CaseTemplate", "TemplateId"] } }
        ProfilesDomainName = { Value = { Ref = "ProfilesDomain" } }
      },
      { for k in keys(local.case_fields) : "${k}Id" => { Value = { "Fn::GetAtt" = [k, "FieldId"] } } }
    )
  }
}

resource "aws_cloudformation_stack" "cases" {
  name          = "${var.prefix}-cases"
  template_body = jsonencode(local.cases_template)
  on_failure    = "DELETE"

  timeouts {
    create = "30m"
    update = "30m"
    delete = "30m"
  }

  depends_on = [time_sleep.connect_ready]
}
