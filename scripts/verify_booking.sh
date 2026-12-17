#!/usr/bin/env bash
# Show the appointments for a plate straight from DynamoDB (proof that a booking was really written).
#   usage: scripts/verify_booking.sh <PLATE>     e.g. scripts/verify_booking.sh SKA1234B
source "$(dirname "${BASH_SOURCE[0]}")/_common.sh"
PLATE="$(echo "${1:?usage: verify_booking.sh <PLATE>}" | tr '[:lower:]' '[:upper:]' | tr -d ' -')"
T="$(tf_map dynamodb_tables appointments)"
aws dynamodb query --table-name "$T" --index-name plate-index \
  --key-condition-expression "plate = :p" --expression-attribute-values "{\":p\":{\"S\":\"$PLATE\"}}" \
  --output json | python3 -c '
import json, sys
items = json.load(sys.stdin)["Items"]
flat = lambda i: {k: list(v.values())[0] for k, v in i.items()}
print(json.dumps([flat(i) for i in items], indent=2) if items else "no appointments for this plate")'
