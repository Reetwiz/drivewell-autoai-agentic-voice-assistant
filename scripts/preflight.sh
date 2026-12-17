#!/usr/bin/env bash
# Read-only checks to run BEFORE `terraform apply`. They catch the failures `terraform plan` cannot see.
# Only one billable call is made: a single ~20-token Bedrock Converse request (< $0.0001).
#   usage: scripts/preflight.sh
source "$(dirname "${BASH_SOURCE[0]}")/_common.sh"

FAIL=0
ok() { printf '  \033[1;32mOK\033[0m   %s\n' "$*"; }
bad() { printf '  \033[1;31mFAIL\033[0m %s\n' "$*"; FAIL=1; }
note() { printf '  \033[1;33mNOTE\033[0m %s\n' "$*"; }

tfvar() { # value of a variable from terraform.tfvars, else the default given
  local v=""
  [[ -f "$INFRA_DIR/terraform.tfvars" ]] && v="$(sed -n -E "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*\"?([^\"#[:space:]]*)\"?.*/\1/p" "$INFRA_DIR/terraform.tfvars" | tail -1)"
  echo "${v:-$2}"
}

info "1/7 local tools"
for t in terraform aws docker python3; do command -v "$t" >/dev/null && ok "$t: $(command -v "$t")" || bad "$t missing"; done
docker buildx version >/dev/null 2>&1 && ok "docker buildx present" || bad "docker buildx plugin missing"
docker info >/dev/null 2>&1 && ok "docker daemon reachable" || bad "docker daemon not reachable (is it running / are you in the docker group?)"
python3 -m pip --version >/dev/null 2>&1 && ok "python3 -m pip available" || bad "python3 -m pip missing (needed to fetch arm64 wheels)"
TFV="$(terraform version -json 2>/dev/null | python3 -c 'import json,sys;print(json.load(sys.stdin)["terraform_version"])' || echo 0)"
python3 - "$TFV" <<'EOF' && ok "terraform $TFV (>= 1.7 needed for terraform test)" || bad "terraform $TFV is too old (need >= 1.7)"
import sys
v = tuple(int(x) for x in sys.argv[1].split(".")[:2])
sys.exit(0 if v >= (1, 7) else 1)
EOF

info "2/7 credentials + region"
if ID="$(aws sts get-caller-identity --output json 2>/dev/null)"; then
  [[ "$(python3 -c 'import json,sys;print(json.load(sys.stdin)["Account"])' <<<"$ID")" == "${DRIVEWELL_ACCOUNT_ID:-unset}" ]] || die "Not the DriveWell assignment account"
  ok "caller: $(echo "$ID" | python3 -c 'import json,sys;d=json.load(sys.stdin);print(d["Account"], d["Arn"])')"
else
  bad "aws sts get-caller-identity failed. Load credentials (source ./keys) and check the WARP CA bundle (AWS_CA_BUNDLE=$AWS_CA_BUNDLE)"
  exit 1
fi
[[ "$AWS_REGION" == "ap-southeast-1" && "$(tfvar region ap-southeast-1)" == "ap-southeast-1" ]] || die "Assignment resources must be provisioned in Singapore"

info "DriveWell incremental budget (USD 30; reserve USD 6 for lag and teardown)"
SPEND="$(aws ce get-cost-and-usage --region us-east-1 --time-period "Start=2026-12-11,End=$(date -u -d tomorrow +%F)" --granularity MONTHLY --metrics UnblendedCost --filter '{"Tags":{"Key":"Project","Values":["DriveWell-Auto-AUTOAI"]}}' --output json)" || die "Cannot read project billing"
python3 -c 'import json,sys; from decimal import Decimal; rows=json.load(sys.stdin)["ResultsByTime"]; tagged=sum(Decimal(r["Total"]["UnblendedCost"]["Amount"]) for r in rows); pending=Decimal(sys.argv[1]); assert pending.is_finite() and pending>=0, "Invalid pending cost"; print(f"Reported tagged: ${tagged:.2f}; estimated untagged/unposted: ${pending:.2f}; stop threshold: $24.00 (not a hard billing cutoff)."); sys.exit(not rows or tagged+pending>=24)' "${DW_PENDING_COST_USD:?Set estimated untagged/unposted DriveWell cost; see submission checklist}" <<<"$SPEND" || die "DriveWell budget check failed"

info "3/7 Bedrock model access (one tiny Converse call)"
MODEL="$(tfvar bedrock_model_id 'global.anthropic.claude-haiku-4-5-20251001-v1:0')"
if OUT="$(aws bedrock-runtime converse --model-id "$MODEL" \
  --messages '[{"role":"user","content":[{"text":"Reply with the single word OK."}]}]' \
  --inference-config '{"maxTokens":5}' --query 'output.message.content[0].text' --output text 2>&1)"; then
  ok "$MODEL answered: $OUT"
else
  bad "$MODEL not invocable: $OUT"
  note "Fix: Bedrock console > Model catalog > Claude Haiku 4.5 > submit the Anthropic use-case form / request access, then rerun."
fi

info "4/7 Amazon Connect"
ALIAS="$(tfvar connect_instance_alias reetwiz-drivewell)"
N_INST="$(aws connect list-instances --query 'length(InstanceSummaryList)' --output text)" || die "Cannot inspect Connect instance usage"
ok "existing Connect instances in $AWS_REGION: $N_INST"
MATCH="$(aws connect list-instances --query "InstanceSummaryList[?InstanceAlias=='$ALIAS'].Id" --output text)" || die "Cannot inspect Connect aliases"
if [[ -n "$MATCH" ]]; then
  bad "an instance with alias '$ALIAS' already exists in this account; set connect_instance_alias to something else"
else
  ok "alias '$ALIAS' not used in this account (global uniqueness is only known at apply; see troubleshooting)"
fi
note "Connect aliases are globally unique; if apply fails with DuplicateResourceException/alias taken, change connect_instance_alias."
if NUM_IDS="$(aws connect list-phone-numbers-v2 --query 'ListPhoneNumbersSummaryList[].PhoneNumberId' --output text 2>/dev/null)"; then
  N_NUM="$(wc -w <<<"$NUM_IDS" | tr -d ' ')"
else
  die "Cannot inspect claimed numbers"
fi
ok "phone numbers already claimed in $AWS_REGION: $N_NUM (each one is billed daily; old workshop numbers are released with their instance)"
if [[ "$(tfvar claim_phone_number true)" == "true" ]]; then
  note "a $(tfvar phone_number_country_code US) $(tfvar phone_number_type DID) number is claimed at apply. Availability is only known then; if the claim fails, see docs/RUNBOOK.md (troubleshooting)."
fi

info "5/7 Connect Cases / Customer Profiles quotas"
N_CASES="$(aws connectcases list-domains --query 'length(domains)' --output text)" || die "Cannot inspect Cases domain usage"
EXISTING_CASES_DOMAIN="$(tfvar existing_cases_domain_id '')"
if [[ -n "$EXISTING_CASES_DOMAIN" ]]; then
  DOMAIN_STATUS="$(aws connectcases get-domain --domain-id "$EXISTING_CASES_DOMAIN" --query domainStatus --output text)" || die "Cannot verify the explicitly authorized existing Cases domain"
  [[ "$DOMAIN_STATUS" == "Active" ]] || die "Existing Cases domain is not Active"
  ok "explicitly authorized existing Cases domain is active; its domain and existing resources will not be managed or deleted"
else
  CASES_LIMIT="$(aws service-quotas get-service-quota --service-code cases --quota-code L-C2B81BC3 --query Quota.Value --output text)" || die "Cannot read the applied Cases domain quota"
  if python3 -c 'import sys; sys.exit(not (int(sys.argv[1]) < float(sys.argv[2])))' "$N_CASES" "$CASES_LIMIT"; then
    ok "Cases domains in use: $N_CASES (applied quota $CASES_LIMIT)"
  else
    bad "$N_CASES Cases domains exist (applied quota $CASES_LIMIT). Do not delete shared resources."
  fi
fi
PROFILES="amazon-connect-$(tfvar owner reetwiz)-drivewell"
MATCH="$(aws customer-profiles list-domains --query "Items[?DomainName=='$PROFILES'].DomainName" --output text)" || die "Cannot inspect Profiles domains"
if [[ -n "$MATCH" ]]; then
  bad "Customer Profiles domain $PROFILES already exists; stop and verify ownership. Do not delete or adopt it."
else
  ok "Customer Profiles domain $PROFILES is free"
fi

info "6/7 AgentCore / Lex leftovers with the same names"
PREFIX="$(tfvar owner reetwiz)-DriveWell"
MATCH="$(aws lexv2-models list-bots --query "botSummaries[?botName=='${PREFIX}-AUTOAI'].botId" --output text)" || die "Cannot inspect Lex bots"
if [[ -n "$MATCH" ]]; then
  bad "Lex bot ${PREFIX}-AUTOAI already exists (left over from an earlier deploy?)"
else
  ok "no Lex bot named ${PREFIX}-AUTOAI"
fi
RT="$(tfvar owner reetwiz)_DriveWell_autoai"
MATCH="$(aws bedrock-agentcore-control list-agent-runtimes --query "agentRuntimes[?agentRuntimeName=='$RT'].agentRuntimeId" --output text)" || die "Cannot inspect AgentCore runtimes"
if [[ -n "$MATCH" ]]; then
  bad "AgentCore runtime $RT already exists"
else
  ok "no AgentCore runtime named $RT"
fi

info "7/7 offline IaC tests"
if terraform -chdir="$INFRA_DIR" init -input=false >/dev/null && terraform -chdir="$INFRA_DIR" validate -no-color >/dev/null; then
  ok "terraform validate"
else
  bad "terraform validate failed (run it in terraform/ to see why)"
fi

echo
if [[ "$FAIL" -ne 0 ]]; then die "preflight found problems; fix them before deploying"; fi
info "preflight passed"
