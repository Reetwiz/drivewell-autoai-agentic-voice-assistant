#!/usr/bin/env bash
# Steps that run after `terraform apply` (deploy.sh calls this). Idempotent, so it is safe to re-run.
#   1. wait for Qdrant on the EC2 instance, then index the knowledge base
#   2. create the service-managed log groups (AgentCore runtime, Connect) with 14-day retention
#   3. smoke test: greeting via session-init, then one agent turn via the Lex bridge
#   usage: scripts/post_deploy.sh
source "$(dirname "${BASH_SOURCE[0]}")/_common.sh"

EMB="$(tf_map lambda_names embedding)"
INIT="$(tf_map lambda_names session_init)"
BRIDGE="$(tf_map lambda_names lex_bridge)"
QID="$(tf_out qdrant_instance_id)"

info "1/3 Qdrant + knowledge base"
STATE="$(aws ec2 describe-instances --instance-ids "$QID" --query 'Reservations[0].Instances[0].State.Name' --output text)"
if [[ "$STATE" != "running" ]]; then
  info "Qdrant instance is $STATE; starting it"
  bash "$DW_ROOT/scripts/qdrant_start.sh"
fi
for i in $(seq 1 30); do
  if invoke_lambda "$EMB" '{"action":"health"}' 2>/dev/null | grep -q '"ok": true'; then
    info "Qdrant healthy"
    break
  fi
  [[ "$i" -eq 30 ]] && die "Qdrant not healthy after ~10 min. Inspect EC2 console output for project instance $QID and the embedding function's logs."
  info "waiting for Qdrant (boot + image pull) ... ($i/30)"
  sleep 20
done
bash "$DW_ROOT/scripts/index_kb.sh"

info "2/3 service-managed log groups (retention 14 days)"
for lg in "$(tf_out runtime_log_group)" "$(tf_out connect_log_group)"; do
  aws logs create-log-group --log-group-name "$lg" 2>/dev/null || true
  aws logs put-retention-policy --log-group-name "$lg" --retention-in-days 14
  info "  $lg"
done

info "3/3 smoke test"
BOT="$(tf_out lex_bot_id)"
ALIAS_ARN="$(tf_out lex_bot_alias_arn)"
VERSION="$(aws lexv2-models describe-bot-alias --bot-id "$BOT" --bot-alias-id "${ALIAS_ARN##*/}" --query botVersion --output text)"
LOCALE="$(aws lexv2-models describe-bot-locale --bot-id "$BOT" --bot-version "$VERSION" --locale-id en_US --query botLocaleStatus --output text)"
[[ "$LOCALE" == Built ]] || die "Published Lex locale $VERSION/en_US is $LOCALE; inspect describe-bot-locale failureReasons before testing"
CID="smoke-$(date +%s)"
GREET="$(invoke_lambda "$INIT" "{\"Details\":{\"ContactData\":{\"ContactId\":\"$CID\",\"CustomerEndpoint\":{}},\"Parameters\":{\"after_hours\":\"false\"}}}")" \
  || die "session-init failed: $GREET"
echo "$GREET" | python3 -c 'import json,sys;d=json.load(sys.stdin);print("  greeting (%s): %s" % (d["greeting_source"], d["greeting"]))'
EVENT="$(python3 - "$CID" <<'EOF'
import json, sys
cid = sys.argv[1]
print(json.dumps({"sessionId": cid, "inputTranscript": "What time do you open on Saturday?",
                  "interpretations": [{"intent": {"name": "FallbackIntent"}}],
                  "sessionState": {"intent": {"name": "FallbackIntent"},
                                   "sessionAttributes": {"contact_id": cid, "customer_phone": "+6591234567",
                                                         "after_hours": "false"}}}))
EOF
)"
TURN="$(invoke_lambda "$BRIDGE" "$EVENT")" || die "lex-bridge failed: $TURN"
echo "$TURN" | python3 -c 'import json,sys;d=json.load(sys.stdin);print("  agent:", d["messages"][0]["content"]);print("  Tool:", d["sessionState"]["sessionAttributes"].get("Tool","(continue)"))'
if echo "$TURN" | grep -q "having trouble right now"; then
  warn "the bridge fell back to the fail-safe message. Run: scripts/trace_call.sh $CID"
fi

echo
terraform -chdir="$INFRA_DIR" output
cat <<EOF

Next (manual, ~10 min). See docs/RUNBOOK.md:
  1. Confirm the SNS subscription email ("AWS Notification - Subscription Confirmation").
  2. Admin password:  $(tf_out connect_admin_password_command)
  3. Log in at $(tf_out connect_login_url) as $(tf_out connect_admin_username)
  4. Open the CCP and dial $(tf_out test_phone_number) (the call enters flow "$(tf_out contact_flow_name)").
  5. To accept escalations, log in as $(tf_out connect_advisor_username) in a second browser profile and set Available:
     $(tf_out connect_advisor_password_command)
EOF
