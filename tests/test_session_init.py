import pytest

from conftest import load_module


@pytest.fixture
def session_init(ddb_tables, monkeypatch):
    monkeypatch.delenv("AGENT_RUNTIME_ARN", raising=False)  # static greeting, no runtime call
    monkeypatch.setenv("DEMO_CALLER_PHONE", "+6591234567")
    monkeypatch.setenv("SELF_TEST_NUMBERS", "+12025550100")
    mod = load_module("session_init_handler", "lambdas/session_init/handler.py")
    mod._table = None
    return mod


def _event(ani):
    return {"Details": {"ContactData": {"ContactId": "c-1", "CustomerEndpoint": {"Address": ani, "Type": "TELEPHONE_NUMBER"}},
                        "Parameters": {"after_hours": "false"}}}


def test_self_dialled_test_call_uses_demo_caller(session_init):
    out = session_init.handler(_event("+12025550100"), None)
    assert out["demo_caller"] == "true"
    assert out["customer_phone"] == "+6591234567"
    assert out["caller_known"] == "true"


def test_real_caller_id_is_not_replaced(session_init):
    out = session_init.handler(_event("+6599990000"), None)
    assert out["demo_caller"] == "false"
    assert out["customer_phone"] == "+6599990000"
    assert out["caller_known"] == "false"
    assert out["greeting"].startswith("Hello")
