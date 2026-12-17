#!/usr/bin/env bash
# Start the Qdrant EC2 instance (RAG layer) and wait until it is running. Data persists on EBS.
source "$(dirname "${BASH_SOURCE[0]}")/_common.sh"
QID="$(tf_out qdrant_instance_id)"
aws ec2 start-instances --instance-ids "$QID" >/dev/null
info "starting $QID ..."
aws ec2 wait instance-running --instance-ids "$QID"
RULE="$(tf_out embedding_warm_rule)"
aws events enable-rule --name "$RULE"
info "running. Qdrant needs ~30-60 s more to come up (docker restart policy). Check: scripts/index_kb.sh"
