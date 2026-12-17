#!/usr/bin/env bash
# Trace ONE call end to end by Contact ID across every log group
# (Connect flow, session-init, Lex bridge, AgentCore agent, MCP tools, RAG embedding, create-case).
#   usage: scripts/trace_call.sh <contact-id> [minutes-back, default 180]
# Find the Contact ID in Connect: Analytics > Contact search, or in the CCP while on the call.
source "$(dirname "${BASH_SOURCE[0]}")/_common.sh"
CID="${1:?usage: trace_call.sh <contact-id> [minutes-back]}"
MIN="${2:-180}"
[[ "$CID" =~ ^[A-Za-z0-9._-]+$ ]] || die "contact id may only contain letters, digits, '.', '_' and '-'"

LGS=()
for fn in $(terraform -chdir="$INFRA_DIR" output -json lambda_names | python3 -c 'import json,sys;print(" ".join(json.load(sys.stdin).values()))'); do
  LGS+=("/aws/lambda/$fn")
done
LGS+=("$(tf_out runtime_log_group)" "$(tf_out connect_log_group)")
EXISTING=()
for g in "${LGS[@]}"; do
  if aws logs describe-log-groups --log-group-name-prefix "$g" --query "logGroups[?logGroupName=='$g'].logGroupName" --output text | grep -q .; then
    EXISTING+=("$g")
  fi
done
[[ ${#EXISTING[@]} -gt 0 ]] || die "no log groups found yet"

# Lambda/agent logs are JSON with contact_id; Connect flow logs carry ContactId.
Q="fields @timestamp, @log, coalesce(event, ContactFlowModuleType) as step, coalesce(tool, Parameters.FunctionArn, '') as detail, coalesce(message, transcript, greeting, error, Results, '') as info
| filter contact_id = '$CID' or ContactId = '$CID' or @message like '$CID'
| sort @timestamp asc
| limit 500"
START=$(( $(date +%s) - MIN * 60 ))
QID="$(aws logs start-query --log-group-names "${EXISTING[@]}" --start-time "$START" --end-time "$(date +%s)" \
  --query-string "$Q" --query queryId --output text)"
info "query $QID over ${#EXISTING[@]} log groups, last $MIN min"
for _ in $(seq 1 60); do
  R="$(aws logs get-query-results --query-id "$QID" --output json)"
  S="$(echo "$R" | python3 -c 'import json,sys;print(json.load(sys.stdin)["status"])')"
  [[ "$S" == "Complete" || "$S" == "Failed" || "$S" == "Cancelled" ]] && break
  sleep 2
done
echo "$R" | python3 -c '
import json, sys
d = json.load(sys.stdin)
rows = [{c["field"]: c["value"] for c in r} for r in d.get("results", [])]
if not rows:
    print("no log lines for this contact id (wrong id, or older than the window?)")
for r in rows:
    grp = r.get("@log", "").split(":")[-1].replace("/aws/lambda/", "").replace("/aws/bedrock-agentcore/runtimes/", "runtime:")
    ts, step, det, inf = r.get("@timestamp", "")[11:23], r.get("step", ""), r.get("detail", ""), r.get("info", "")
    print("%-12s  %-38s  %-28s  %-30s  %s" % (ts, grp[:38], step[:28], det[:30], inf[:160]))
print("\n%d lines, status=%s" % (len(rows), d["status"]))'
