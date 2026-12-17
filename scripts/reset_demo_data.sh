#!/usr/bin/env bash
# Restore the demo data to the seed state before an evaluation run or a recording.
#  * deletes ALL items in appointments, sessions, call-outcomes, call-metrics (unless --keep-metrics)
#  * re-writes every seed item (customers, vehicles, services, recalls, jobs, appointments)
#   usage: scripts/reset_demo_data.sh [--keep-metrics] [--yes]
source "$(dirname "${BASH_SOURCE[0]}")/_common.sh"
KEEP=0
YES=0
for a in "$@"; do
  case "$a" in --keep-metrics) KEEP=1 ;; --yes) YES=1 ;; *) die "unknown flag $a" ;; esac
done
[[ "$YES" -eq 1 ]] || confirm "Wipe demo bookings/sessions$([[ $KEEP -eq 0 ]] && echo '/metrics') and restore seed data?" || die "aborted"

TABLES_JSON="$(terraform -chdir="$INFRA_DIR" output -json dynamodb_tables)"
tbl() { echo "$TABLES_JSON" | python3 -c "import json,sys;print(json.load(sys.stdin)['$1'])"; }

wipe() { # table hash_key [range_key]
  local t="$1" sk="${3:-}" proj="$2" n=0
  [[ -n "$sk" ]] && proj="$2,$3"
  while read -r key; do
    [[ -z "$key" ]] && continue
    aws dynamodb delete-item --table-name "$t" --key "$key"
    n=$((n + 1))
  done < <(aws dynamodb scan --table-name "$t" --projection-expression "$proj" --output json |
    python3 -c 'import json,sys;[print(json.dumps(i)) for i in json.load(sys.stdin)["Items"]]')
  info "wiped $n items from $t"
}

wipe "$(tbl appointments)" appointment_id
wipe "$(tbl sessions)" session_id
if [[ "$KEEP" -eq 0 ]]; then
  wipe "$(tbl call_outcomes)" contact_id logged_at
  wipe "$(tbl call_metrics)" contact_id
fi

# Same conversion as terraform/dynamodb.tf (seed_numeric_attrs -> N, everything else -> S).
python3 - "$DW_ROOT/terraform/seed/seed_data.json" "$TABLES_JSON" > /tmp/dw_seed_items.jsonl <<'PY'
import json, sys
seed = json.load(open(sys.argv[1])); tables = json.loads(sys.argv[2])
numeric = {"year", "mileage_km", "warranty_km_limit", "price_sgd", "duration_minutes", "year_from", "year_to"}
for name in ("customers", "vehicles", "services", "recalls", "jobs", "appointments"):
    for item in seed[name]:
        ddb = {k: ({"N": str(v)} if k in numeric else {"S": str(v)}) for k, v in item.items()}
        print(json.dumps({"table": tables[name], "item": ddb}))
PY
n=0
while read -r line; do
  t="$(echo "$line" | python3 -c 'import json,sys;print(json.load(sys.stdin)["table"])')"
  i="$(echo "$line" | python3 -c 'import json,sys;print(json.dumps(json.load(sys.stdin)["item"]))')"
  aws dynamodb put-item --table-name "$t" --item "$i"
  n=$((n + 1))
done < /tmp/dw_seed_items.jsonl
rm -f /tmp/dw_seed_items.jsonl
aws ssm put-parameter --name "$(tf_out fault_injection_parameter)" --value none --type String --overwrite >/dev/null
info "restored $n seed items; fault injection reset to none"
