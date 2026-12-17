import urllib.parse

import dw_common


def test_runtime_url_encodes_arn():
    arn = "arn:aws:bedrock-agentcore:ap-southeast-1:123456789012:runtime/reetwiz_DriveWell_autoai-AbC123"
    url = dw_common.runtime_invocation_url(arn, "ap-southeast-1")
    assert url.startswith("https://bedrock-agentcore.ap-southeast-1.amazonaws.com/runtimes/")
    assert urllib.parse.quote(arn, safe="") in url and url.endswith("/invocations?qualifier=DEFAULT")


def test_runtime_session_id_is_long_enough_and_stable():
    a = dw_common.runtime_session_id("c-1")
    assert len(a) >= 33 and a == dw_common.runtime_session_id("c-1") and a != dw_common.runtime_session_id("c-2")
    real = "5f2a9a3e-1b2c-4d5e-8f90-1234567890ab"
    assert len(dw_common.runtime_session_id(real)) >= 33


def test_signed_request_has_sigv4_headers(monkeypatch):
    url, headers = dw_common.signed_request("https://bedrock-agentcore.ap-southeast-1.amazonaws.com/runtimes/x/invocations",
                                            b"{}", "ap-southeast-1", "bedrock-agentcore", {"X-Test": "1"})
    auth = headers.get("Authorization", "")
    assert auth.startswith("AWS4-HMAC-SHA256") and "bedrock-agentcore/aws4_request" in auth
    assert "X-Amz-Date" in headers and headers.get("X-Test") == "1"
