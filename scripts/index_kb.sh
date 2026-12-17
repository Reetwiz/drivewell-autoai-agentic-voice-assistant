#!/usr/bin/env bash
# (Re)index the knowledge base (embedding/kb/*.md, baked into the image) into Qdrant, then run a test search.
#   usage: scripts/index_kb.sh ["test query"]
source "$(dirname "${BASH_SOURCE[0]}")/_common.sh"
EMB="$(tf_map lambda_names embedding)"
info "indexing knowledge base via $EMB"
invoke_lambda "$EMB" '{"action":"index"}'
Q="${1:-Is my warranty still valid if I service my car somewhere else?}"
info "test search: $Q"
invoke_lambda "$EMB" "$(python3 -c 'import json,sys;print(json.dumps({"query":sys.argv[1],"top_k":2}))' "$Q")" |
  python3 -c 'import json,sys;d=json.load(sys.stdin);[print("  %.3f %s / %s" % (r["score"], r["title"], r["section"])) for r in d.get("results",[])] or print(d)'
