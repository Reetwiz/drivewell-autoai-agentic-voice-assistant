#!/usr/bin/env bash
# Stop the Qdrant EC2 instance between test sessions (saves ~$0.0146/h compute + $0.005/h public IPv4).
# While stopped, search_policies fails and the agent says it is not sure and offers an advisor.
source "$(dirname "${BASH_SOURCE[0]}")/_common.sh"
QID="$(tf_out qdrant_instance_id)"
RULE="$(tf_out embedding_warm_rule)"
aws ec2 stop-instances --instance-ids "$QID" >/dev/null
aws events disable-rule --name "$RULE"
info "stopping $QID ..."
aws ec2 wait instance-stopped --instance-ids "$QID"
info "stopped. Restart with scripts/qdrant_start.sh"
