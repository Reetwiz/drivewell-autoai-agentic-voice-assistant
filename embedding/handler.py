"""Self-hosted embedding + retrieval Lambda (container image).

* Embedding model: BAAI/bge-small-en-v1.5 (open source, 384 dimensions), run with
  fastembed/ONNX inside this container. The weights are baked into the image at
  build time, so nothing is downloaded at runtime.
* Vector DB: self-hosted Qdrant on an EC2 t3.micro, reached over the VPC private IP.

Invocation shapes:
  AgentCore Gateway tool "search_policies": {"query": "...", "top_k": 3, "contact_id": "..."}
  Admin/indexing (scripts/index_kb.sh):      {"action": "index"} | {"action": "search", "query": "..."}
  Health / keep-warm:                        {"action": "health"} | {"action": "warm"}
"""
import glob
import json
import os
import re
import time
import urllib.error
import urllib.request
import uuid

os.environ.setdefault("HF_HUB_OFFLINE", "1")

from fastembed import TextEmbedding  # noqa: E402

MODEL_NAME = os.environ.get("EMBED_MODEL", "BAAI/bge-small-en-v1.5")
QUERY_PREFIX = "Represent this sentence for searching relevant passages: "
COLLECTION = os.environ.get("QDRANT_COLLECTION", "drivewell_policies")
KB_DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "kb")
VECTOR_SIZE = 384

_model = None


def log(event, **fields):
    print(json.dumps({"event": event, "component": "embedding", "ts": round(time.time(), 3), **fields}, default=str))


def model():
    global _model
    if _model is None:
        _model = TextEmbedding(model_name=MODEL_NAME, cache_dir=os.environ.get("FASTEMBED_CACHE_PATH", "/opt/models"),
                               local_files_only=True)
    return _model


def embed(texts):
    return [v.tolist() for v in model().embed(texts)]


# ------------------------------------------------------------ qdrant REST
def qdrant(method, path, body=None, timeout=10):
    url = os.environ.get("QDRANT_URL", "http://localhost:6333").rstrip("/") + path
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, method=method, headers={"Content-Type": "application/json"})
    if os.environ.get("QDRANT_API_KEY"):
        req.add_header("api-key", os.environ["QDRANT_API_KEY"])
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            return resp.status, json.loads(resp.read() or b"{}")
    except urllib.error.HTTPError as exc:
        return exc.code, {"error": exc.read()[:300].decode("utf-8", "replace")}


# ------------------------------------------------------------ indexing
def chunk_documents():
    chunks = []
    for path in sorted(glob.glob(os.path.join(KB_DIR, "*.md"))):
        doc_id = os.path.splitext(os.path.basename(path))[0]
        with open(path, encoding="utf-8") as fh:
            text = fh.read()
        title_match = re.search(r"^#\s+(.+)$", text, re.MULTILINE)
        title = title_match.group(1).strip() if title_match else doc_id
        sections = re.split(r"^##\s+", text, flags=re.MULTILINE)
        intro = re.sub(r"^#\s+.+$", "", sections[0], flags=re.MULTILINE).strip()
        parts = ([("Overview", intro)] if intro else []) + [
            (s.splitlines()[0].strip(), "\n".join(s.splitlines()[1:]).strip()) for s in sections[1:]]
        for i, (heading, body) in enumerate(parts):
            if not body:
                continue
            chunks.append({"id": str(uuid.uuid5(uuid.NAMESPACE_URL, f"{doc_id}#{i}")), "doc_id": doc_id,
                           "title": title, "section": heading, "text": f"{title} - {heading}\n{body}"})
    return chunks


def index_all():
    chunks = chunk_documents()
    qdrant("DELETE", f"/collections/{COLLECTION}")
    status, body = qdrant("PUT", f"/collections/{COLLECTION}",
                          {"vectors": {"size": VECTOR_SIZE, "distance": "Cosine"}})
    if status >= 300:
        raise RuntimeError(f"create collection failed: {status} {body}")
    vectors = embed([c["text"] for c in chunks])
    points = [{"id": c["id"], "vector": v, "payload": {k: c[k] for k in ("doc_id", "title", "section", "text")}}
              for c, v in zip(chunks, vectors)]
    status, body = qdrant("PUT", f"/collections/{COLLECTION}/points?wait=true", {"points": points}, timeout=30)
    if status >= 300:
        raise RuntimeError(f"upsert failed: {status} {body}")
    docs = sorted({c["doc_id"] for c in chunks})
    log("index_complete", chunks=len(points), documents=docs)
    return {"ok": True, "indexed_chunks": len(points), "documents": docs}


def search(query, top_k=3, contact_id="unknown"):
    query = (query or "").strip()
    if not query:
        return {"ok": False, "error": "query is required"}
    top_k = max(1, min(int(top_k or 3), 5))
    started = time.time()
    vector = embed([QUERY_PREFIX + query])[0]
    body = {"query": vector, "limit": top_k, "with_payload": True}
    status, resp = qdrant("POST", f"/collections/{COLLECTION}/points/query", body)
    if status == 404:
        log("collection_missing_reindexing", contact_id=contact_id)
        index_all()
        status, resp = qdrant("POST", f"/collections/{COLLECTION}/points/query", body)
    if status >= 300:
        raise RuntimeError(f"qdrant query failed: {status} {resp}")
    points = resp.get("result", {}).get("points", [])
    results = [{"doc_id": p["payload"]["doc_id"], "title": p["payload"]["title"], "section": p["payload"]["section"],
                "score": round(p.get("score", 0.0), 4), "text": p["payload"]["text"][:900]} for p in points]
    log("search", contact_id=contact_id, query=query, latency_ms=int((time.time() - started) * 1000),
        hits=[(r["doc_id"], r["section"], r["score"]) for r in results])
    return {"ok": True, "query": query, "results": results}


def handler(event, context):
    event = event or {}
    action = event.get("action")
    if action == "index":
        return index_all()
    if action == "warm":
        # Scheduled keep-warm ping (EventBridge). Loads the model; never touches Qdrant, so it cannot fail while the EC2 is stopped.
        started = time.time()
        embed(["warm up"])
        return {"ok": True, "warm_ms": int((time.time() - started) * 1000)}
    if action == "health":
        status, body = qdrant("GET", "/collections")
        return {"ok": status == 200, "qdrant_status": status, "collections": body.get("result")}
    return search(event.get("query"), event.get("top_k", 3), event.get("contact_id", "unknown"))
