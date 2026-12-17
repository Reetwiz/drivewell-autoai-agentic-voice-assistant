#!/usr/bin/env bash
# Tool-failure scenario switch (Assignment: "simulate a tool failure and show recovery").
#   usage: scripts/fault_inject.sh <tool_name|all|none>
#   e.g.   scripts/fault_inject.sh book_service   -> book_service raises an error
#          scripts/fault_inject.sh none           -> back to normal
# The tools Lambda caches the value for up to 10 seconds.
source "$(dirname "${BASH_SOURCE[0]}")/_common.sh"
VALID="none all verify_vehicle book_service cancel_service check_job_status get_service_quote check_warranty check_recall_status log_call_outcome"
T="${1:?usage: fault_inject.sh <tool_name|all|none>}"
[[ " $VALID " == *" $T "* ]] || die "unknown value '$T'. Valid: $VALID"
P="$(tf_out fault_injection_parameter)"
aws ssm put-parameter --name "$P" --value "$T" --type String --overwrite >/dev/null
info "$P = $T (takes effect within ~10 s)"
