"""Shared helpers for the DriveWell Lambda functions.

Terraform packages this file into every Lambda zip (see infra/lambdas.tf).
It uses only the standard library and botocore, because the boto3 bundled with
the Lambda managed runtime may not include the bedrock-agentcore client.
"""
import json
import os
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid

import botocore.session
from botocore.auth import SigV4Auth
from botocore.awsrequest import AWSRequest

_BOTO_SESSION = None


def log(event, **fields):
    """Emit one structured JSON log line. Every line carries contact_id, so one
    Logs Insights query can trace a single call across all log groups."""
    record = {"event": event, "component": os.environ.get("DW_COMPONENT", "lambda"), "ts": round(time.time(), 3)}
    record.update(fields)
    print(json.dumps(record, default=str))


def runtime_session_id(contact_id):
    """AgentCore Runtime session IDs must be 33-256 characters. A Connect contact ID is a
    36-character UUID, so prefixing it gives one microVM session per phone call."""
    base = (contact_id or "").strip() or uuid.uuid4().hex
    sid = "dw-call-" + "".join(c for c in base if c.isalnum() or c == "-")
    if len(sid) < 33:
        sid = sid + "-" + uuid.uuid5(uuid.NAMESPACE_URL, sid).hex
    return sid[:256]


def runtime_invocation_url(runtime_arn, region, qualifier="DEFAULT"):
    encoded = urllib.parse.quote(runtime_arn, safe="")
    return (
        f"https://bedrock-agentcore.{region}.amazonaws.com/runtimes/{encoded}/invocations"
        f"?qualifier={urllib.parse.quote(qualifier, safe='')}"
    )


def _credentials():
    global _BOTO_SESSION
    if _BOTO_SESSION is None:
        _BOTO_SESSION = botocore.session.get_session()
    creds = _BOTO_SESSION.get_credentials()
    if creds is None:
        raise RuntimeError("No AWS credentials available")
    return creds.get_frozen_credentials()


def signed_request(url, body, region, service, extra_headers=None):
    """Return (url, headers) for a SigV4-signed POST."""
    headers = {"Content-Type": "application/json", "Accept": "application/json"}
    if extra_headers:
        headers.update(extra_headers)
    req = AWSRequest(method="POST", url=url, data=body, headers=headers)
    SigV4Auth(_credentials(), service, region).add_auth(req)
    return url, dict(req.headers.items())


class RuntimeInvokeError(Exception):
    pass


def invoke_runtime(runtime_arn, payload, contact_id, timeout_s, region=None):
    """Call InvokeAgentRuntime over HTTPS (the same request as boto3's
    bedrock-agentcore invoke_agent_runtime). Returns the container's decoded JSON body."""
    region = region or os.environ.get("AWS_REGION", "ap-southeast-1")
    url = runtime_invocation_url(runtime_arn, region)
    body = json.dumps(payload).encode("utf-8")
    url, headers = signed_request(
        url, body, region, "bedrock-agentcore",
        {"X-Amzn-Bedrock-AgentCore-Runtime-Session-Id": runtime_session_id(contact_id)},
    )
    request = urllib.request.Request(url, data=body, headers=headers, method="POST")
    try:
        with urllib.request.urlopen(request, timeout=timeout_s) as resp:
            raw = resp.read()
    except urllib.error.HTTPError as exc:
        detail = exc.read()[:500].decode("utf-8", "replace")
        raise RuntimeInvokeError(f"HTTP {exc.code}: {detail}") from exc
    except (urllib.error.URLError, TimeoutError, OSError) as exc:
        raise RuntimeInvokeError(f"{type(exc).__name__}: {exc}") from exc
    try:
        return json.loads(raw)
    except ValueError as exc:
        raise RuntimeInvokeError(f"Non-JSON runtime response: {raw[:200]!r}") from exc
