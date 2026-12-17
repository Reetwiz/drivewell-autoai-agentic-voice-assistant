"""AgentCore Runtime HTTP contract: 0.0.0.0:8080, GET /ping, POST /invocations."""
import json
import os
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import agent


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = "DriveWellAutoAI/1.0"

    def _send(self, code, payload):
        body = json.dumps(payload).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):  # noqa: N802
        if self.path.split("?")[0] == "/ping":
            self._send(200, {"status": "Healthy", "time_of_last_update": int(time.time())})
        else:
            self._send(404, {"error": "not found"})

    def do_POST(self):  # noqa: N802
        if self.path.split("?")[0] != "/invocations":
            self._send(404, {"error": "not found"})
            return
        try:
            length = int(self.headers.get("Content-Length") or 0)
            payload = json.loads(self.rfile.read(length) or b"{}")
            if not isinstance(payload, dict):
                raise ValueError("payload must be a JSON object")
        except ValueError as exc:
            self._send(400, {"error": f"bad request: {exc}"})
            return
        try:
            result = agent.handle(payload)
        except Exception as exc:  # noqa: BLE001 - always answer so Lex/Connect can escalate cleanly
            agent.log("invocation_error", contact_id=payload.get("contact_id"), error=f"{type(exc).__name__}: {exc}")
            result = {"tool": "Escalate", "message": "I'm sorry, I'm having trouble. Let me connect you with a service advisor.",
                      "escalation_reason": f"AUTOAI internal error ({type(exc).__name__})", "intent": payload.get("lex_intent", "unknown")}
        self._send(200, result)

    def log_message(self, fmt, *args):
        sys.stderr.write("%s\n" % (fmt % args))


def main():
    port = int(os.environ.get("PORT", "8080"))
    server = ThreadingHTTPServer(("0.0.0.0", port), Handler)
    agent.log("server_start", port=port, model=os.environ.get("MODEL_ID"), gateway=os.environ.get("GATEWAY_URL"))
    server.serve_forever()


if __name__ == "__main__":
    main()
