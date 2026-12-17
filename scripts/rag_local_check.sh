#!/usr/bin/env bash
# Offline RAG check (no AWS, no cost): builds the embedding image, runs it with Qdrant in local Docker,
# indexes the six KB documents and checks that every paraphrased query in eval/rag_queries.txt
# returns the expected document. Pass = expected document in the top 3 (what the agent's
# search_policies tool hands to the model); top-1 accuracy is reported as well.   usage: scripts/rag_local_check.sh [--keep]
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
QDRANT_VERSION="${QDRANT_VERSION:-v1.15.5}"
PORT="${PORT:-19000}"
NET=dw-rag-check

cleanup() { docker rm -f dw-rag-qdrant dw-rag-embed >/dev/null 2>&1 || true; docker network rm "$NET" >/dev/null 2>&1 || true; }
[[ "${1:-}" == "--keep" ]] || trap cleanup EXIT
cleanup

"$ROOT/scripts/build_push_image.sh" embedding local/drivewell-embedding check local --no-push >/tmp/dw-rag-build.log 2>&1 \
  || { tail -20 /tmp/dw-rag-build.log; exit 1; }
docker network create "$NET" >/dev/null
docker run -d --name dw-rag-qdrant --network "$NET" -e QDRANT__SERVICE__API_KEY=local "qdrant/qdrant:$QDRANT_VERSION" >/dev/null
docker run -d --name dw-rag-embed --network "$NET" -p "$PORT:8080" -e QDRANT_URL=http://dw-rag-qdrant:6333 \
  -e QDRANT_API_KEY=local local/drivewell-embedding:check >/dev/null

invoke() { curl -s -m120 -XPOST "localhost:$PORT/2015-03-31/functions/function/invocations" -d "$1"; }
for _ in $(seq 1 30); do invoke '{"action":"health"}' >/dev/null 2>&1 && break; sleep 2; done
echo "index: $(invoke '{"action":"index"}' | head -c 200)"

pass=0; pass3=0; total=0
while IFS='|' read -r expected query; do
  [[ -z "${expected// }" || "$expected" == \#* ]] && continue
  expected="$(echo "$expected" | xargs)"; query="$(echo "$query" | xargs)"
  total=$((total + 1))
  body="$(python3 -c 'import json,sys; print(json.dumps({"query": sys.argv[1], "top_k": 3}))' "$query")"
  line="$(invoke "$body" | python3 -c '
import json, sys
exp = sys.argv[1]
r = json.load(sys.stdin)["results"]
top = r[0]
rank = next((i + 1 for i, x in enumerate(r) if x["doc_id"] == exp), None)
d, sec, sc = top["doc_id"], top["section"], top["score"]
print(("PASS" if d == exp else "PASS@3" if rank else "FAIL") + f" top={d}/{sec} score={sc:.3f} expected_rank={rank}")
' "$expected")"
  [[ "$line" == "PASS "* ]] && pass=$((pass + 1))
  [[ "$line" == PASS* ]] && pass3=$((pass3 + 1))
  printf '%s | %s\n' "$line" "$query"
done < "$ROOT/eval/rag_queries.txt"
echo "RAG top-1 accuracy: $pass/$total   top-3 recall: $pass3/$total"
[[ "$pass3" == "$total" ]]
