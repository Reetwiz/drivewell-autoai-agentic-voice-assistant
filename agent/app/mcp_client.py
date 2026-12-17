"""Minimal MCP (Model Context Protocol) client for AgentCore Gateway with AWS_IAM auth.

This is how AUTOAI reaches its Lambda tools: JSON-RPC 2.0 over streamable HTTP,
with every request SigV4-signed (service "bedrock-agentcore") using the
runtime execution role. Only the standard library and botocore are needed.
"""
import itertools
import json
import threading
import time
import urllib.error
import urllib.request

import botocore.session
from botocore.auth import SigV4Auth
from botocore.awsrequest import AWSRequest

PROTOCOL_VERSION = "2025-03-26"


class McpError(Exception):
    pass


class McpClient:
    def __init__(self, url, region, timeout_s=12.0):
        self.url = url.rstrip("/")
        if not self.url.endswith("/mcp"):
            self.url += "/mcp"
        self.region = region
        self.timeout_s = timeout_s
        self._session = botocore.session.get_session()
        self._ids = itertools.count(1)
        self._lock = threading.Lock()
        self._mcp_session_id = None
        self._initialized = False
        self._tools = None
        self._tools_at = 0.0

    # ------------------------------------------------------------ transport
    def _post(self, message, timeout_s=None):
        body = json.dumps(message).encode("utf-8")
        headers = {"Content-Type": "application/json", "Accept": "application/json, text/event-stream"}
        if self._mcp_session_id:
            headers["Mcp-Session-Id"] = self._mcp_session_id
        if self._initialized:
            headers["MCP-Protocol-Version"] = PROTOCOL_VERSION
        req = AWSRequest(method="POST", url=self.url, data=body, headers=headers)
        SigV4Auth(self._session.get_credentials().get_frozen_credentials(), "bedrock-agentcore", self.region).add_auth(req)
        http_req = urllib.request.Request(self.url, data=body, headers=dict(req.headers.items()), method="POST")
        try:
            with urllib.request.urlopen(http_req, timeout=timeout_s or self.timeout_s) as resp:
                sid = resp.headers.get("Mcp-Session-Id")
                if sid:
                    self._mcp_session_id = sid
                ctype = resp.headers.get("Content-Type", "")
                raw = resp.read().decode("utf-8")
        except urllib.error.HTTPError as exc:
            raise McpError(f"Gateway HTTP {exc.code}: {exc.read()[:300].decode('utf-8', 'replace')}") from exc
        except (urllib.error.URLError, TimeoutError, OSError) as exc:
            raise McpError(f"Gateway unreachable: {type(exc).__name__}: {exc}") from exc
        if "id" not in message:
            return None
        return self._parse(raw, ctype, message["id"])

    @staticmethod
    def _parse(raw, ctype, msg_id):
        if not raw.strip():
            raise McpError("Empty response from gateway")
        candidates = []
        if "text/event-stream" in ctype or raw.lstrip().startswith(("event:", "data:")):
            for line in raw.splitlines():
                if line.startswith("data:"):
                    try:
                        candidates.append(json.loads(line[5:].strip()))
                    except ValueError:
                        continue
        else:
            parsed = json.loads(raw)
            candidates = parsed if isinstance(parsed, list) else [parsed]
        for c in candidates:
            if isinstance(c, dict) and c.get("id") == msg_id:
                if "error" in c:
                    raise McpError(f"MCP error {c['error'].get('code')}: {c['error'].get('message')}")
                return c.get("result", {})
        raise McpError(f"No JSON-RPC response with id {msg_id}")

    def _rpc(self, method, params=None, timeout_s=None):
        return self._post({"jsonrpc": "2.0", "id": next(self._ids), "method": method, "params": params or {}}, timeout_s)

    # ------------------------------------------------------------ protocol
    def initialize(self):
        with self._lock:
            if self._initialized:
                return
            self._rpc("initialize", {"protocolVersion": PROTOCOL_VERSION, "capabilities": {},
                                     "clientInfo": {"name": "drivewell-autoai", "version": "1.0"}})
            self._initialized = True
            try:
                self._post({"jsonrpc": "2.0", "method": "notifications/initialized"})
            except McpError:
                pass

    def list_tools(self, max_age_s=300):
        if self._tools is not None and time.time() - self._tools_at < max_age_s:
            return self._tools
        self.initialize()
        tools, cursor = [], None
        for _ in range(20):
            result = self._rpc("tools/list", {"cursor": cursor} if cursor else {})
            tools.extend(result.get("tools", []))
            cursor = result.get("nextCursor")
            if not cursor:
                break
        self._tools, self._tools_at = tools, time.time()
        return tools

    def call_tool(self, name, arguments, timeout_s=None):
        """Return (payload_dict, is_error)."""
        self.initialize()
        result = self._rpc("tools/call", {"name": name, "arguments": arguments}, timeout_s)
        texts = [c.get("text", "") for c in result.get("content", []) if c.get("type") == "text"]
        joined = "\n".join(texts).strip()
        try:
            payload = json.loads(joined) if joined else {}
        except ValueError:
            payload = {"result": joined}
        if not isinstance(payload, dict):
            payload = {"result": payload}
        if isinstance(result.get("structuredContent"), dict) and not payload:
            payload = result["structuredContent"]
        return payload, bool(result.get("isError"))
