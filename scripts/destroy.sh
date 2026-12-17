#!/usr/bin/env bash
# Delete EVERYTHING this project created, so no cost keeps accruing. Run after you've captured
# screenshots/evidence and submitted. Irreversible: the Connect instance, call recordings/logs,
# cases and DynamoDB data are deleted.
#   usage: scripts/destroy.sh [--yes]
source "$(dirname "${BASH_SOURCE[0]}")/_common.sh"
need terraform
need aws
require_assignment_context
[[ "${1:-}" == "--yes" ]] || confirm "Destroy the whole DriveWell stack in $AWS_REGION?" || die "aborted"

# Read names before the state is gone.
RUNTIME_LG="$(tf_out runtime_log_group 2>/dev/null || true)"
CONNECT_LG="$(tf_out connect_log_group 2>/dev/null || true)"
PREFIX="$(terraform -chdir="$INFRA_DIR" console <<<'local.prefix' 2>/dev/null | tr -d '"' || true)"

info "terraform destroy (10-40 min: Lambda VPC network interfaces can take a while to be released)"
umask 077
PLAN="$(mktemp)"
trap 'rm -f "$PLAN"' EXIT
terraform -chdir="$INFRA_DIR" plan -destroy -input=false -out="$PLAN"
terraform -chdir="$INFRA_DIR" show -json "$PLAN" | python3 "$DW_ROOT/scripts/check_plan.py" destroy
if ! terraform -chdir="$INFRA_DIR" apply -input=false "$PLAN"; then
  warn "destroy did not finish. The usual cause is the embedding Lambda's VPC ENIs or the security groups still being released."
  warn "Wait 10-20 minutes and run scripts/destroy.sh again. It resumes where it stopped."
  exit 1
fi

info "deleting service-created log groups"
for lg in "$RUNTIME_LG" "$CONNECT_LG"; do
  [[ "$lg" =~ ^/aws/bedrock-agentcore/runtimes/reetwiz_DriveWell_autoai-[[:alnum:]]+-DEFAULT$ || "$lg" =~ ^/aws/connect/reetwiz-drivewell(-[a-z0-9-]+)?$ ]] || continue
  if result="$(aws logs delete-log-group --log-group-name "$lg" 2>&1)"; then
    info "  deleted $lg"
  elif [[ "$result" != *'(ResourceNotFoundException)'* ]]; then
    die "Could not remove $lg: $result"
  fi
done

info "checking for leftovers tagged Project=DriveWell-Auto-AUTOAI"
LEFT="$(aws resourcegroupstaggingapi get-resources --tag-filters Key=Project,Values=DriveWell-Auto-AUTOAI Key=Owner,Values=reetwiz \
  --query 'ResourceTagMappingList[].ResourceARN' --output text)" || die "Cannot verify remaining resources"
if [[ -n "$LEFT" && "$LEFT" != "None" ]]; then
  warn "still tagged (the tagging index can lag up to ~1 h after deletion; re-check later):"
  echo "$LEFT" | tr '\t' '\n' | sed 's/^/    /'
  exit 1
else
  info "no tagged resources left"
fi
[[ -n "$PREFIX" ]] && info "also confirm in the console: Connect instances, Lex bots, Cases domains, CloudFormation stacks named ${PREFIX}-*"
info "done. Check Billing > Bills over the next 24 h; Cost Explorer lags up to a day."
