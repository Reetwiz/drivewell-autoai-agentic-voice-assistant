#!/usr/bin/env bash
# One-command deploy: preflight -> terraform plan -> (confirm) -> apply -> post-deploy steps.
# Safe to re-run: Terraform is idempotent and the post-deploy steps are too.
#   usage: scripts/deploy.sh [--skip-preflight] [--auto-approve]
source "$(dirname "${BASH_SOURCE[0]}")/_common.sh"

SKIP_PREFLIGHT=0
AUTO=0
for a in "$@"; do
  case "$a" in
    --skip-preflight) SKIP_PREFLIGHT=1 ;;
    --auto-approve) AUTO=1 ;;
    *) die "unknown flag $a" ;;
  esac
done

need terraform
need aws
need docker
require_assignment_context

if [[ "$SKIP_PREFLIGHT" -eq 0 ]]; then
  bash "$DW_ROOT/scripts/preflight.sh"
fi

info "terraform init"
terraform -chdir="$INFRA_DIR" init -input=false >/dev/null

info "terraform plan"
umask 077
PLAN="$(mktemp)"
trap 'rm -f "$PLAN"' EXIT
terraform -chdir="$INFRA_DIR" plan -input=false -out="$PLAN"
terraform -chdir="$INFRA_DIR" show -json "$PLAN" | python3 "$DW_ROOT/scripts/check_plan.py" deploy
if [[ "$AUTO" -eq 0 ]]; then
  confirm "Apply this plan? It creates billable resources in $AWS_REGION" || die "aborted (nothing was created)"
fi

info "terraform apply (15-25 min on first run: Connect instance, image builds, Lex build, Cases domain)"
terraform -chdir="$INFRA_DIR" apply -input=false "$PLAN"

bash "$DW_ROOT/scripts/post_deploy.sh"
