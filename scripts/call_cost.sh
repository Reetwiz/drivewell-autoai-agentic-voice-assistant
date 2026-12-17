#!/usr/bin/env bash
# Per-call token usage and Bedrock cost, recorded by the agent in the call-metrics DynamoDB table.
#   usage: scripts/call_cost.sh [contact-id]     (no argument: all calls, most expensive first)
source "$(dirname "${BASH_SOURCE[0]}")/_common.sh"
T="$(tf_map dynamodb_tables call_metrics)"
if [[ -n "${1:-}" ]]; then
  aws dynamodb get-item --table-name "$T" --key "{\"contact_id\":{\"S\":\"$1\"}}" --output json > /tmp/dw_cost.json
  python3 - <<'PY'
import json
item = json.load(open("/tmp/dw_cost.json")).get("Item")
print(json.dumps({k: list(v.values())[0] for k, v in item.items()}, indent=2) if item else "no metrics for that contact id")
PY
else
  aws dynamodb scan --table-name "$T" --output json > /tmp/dw_cost.json
  python3 - <<'PY'
import json
items = [{k: list(v.values())[0] for k, v in i.items()} for i in json.load(open("/tmp/dw_cost.json"))["Items"]]
items.sort(key=lambda i: float(i.get("cost_usd", 0)), reverse=True)
print(f"{'contact_id':40} {'turns':>5} {'in_tok':>8} {'out_tok':>8} {'cost_usd':>10}")
for i in items:
    print(f"{i['contact_id'][:40]:40} {i.get('turns','0'):>5} {i.get('input_tokens','0'):>8} {i.get('output_tokens','0'):>8} {float(i.get('cost_usd',0)):>10.5f}")
tot = sum(float(i.get("cost_usd", 0)) for i in items)
print(f"\n{len(items)} calls, total Bedrock cost ${tot:.4f}, average ${tot / max(len(items), 1):.5f}/call")
PY
fi
rm -f /tmp/dw_cost.json
