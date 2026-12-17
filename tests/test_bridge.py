import pytest

from conftest import load_module


@pytest.fixture
def bridge(monkeypatch):
    monkeypatch.setenv("AGENT_RUNTIME_ARN", "arn:aws:bedrock-agentcore:ap-southeast-1:123456789012:runtime/rt-abc")
    return load_module("bridge_handler", "lambdas/lex_bridge/handler.py")


def lex_event(text, intent="FallbackIntent", attrs=None):
    return {"sessionId": "s1", "inputTranscript": text, "interpretations": [{"intent": {"name": intent}}],
            "sessionState": {"intent": {"name": intent}, "sessionAttributes": attrs or {"contact_id": "c-1"}}}


@pytest.mark.parametrize("text", [
    "my brakes just failed", "Help, my brakes stopped working on the expressway!", "I have no brakes",
    "I lost my steering", "the steering is not responding", "I can't steer the car",
    "sudden acceleration, the car won't slow down", "the accelerator pedal is stuck",
    "my car is on fire", "there are flames coming from the engine", "smoke pouring out of the bonnet",
])
def test_emergency_phrases_escalate_without_calling_llm(bridge, monkeypatch, text):
    monkeypatch.setattr(bridge, "invoke_runtime", lambda *a, **k: pytest.fail("runtime must not be called"))
    r = bridge.handler(lex_event(text), None)
    assert r["sessionState"]["dialogAction"]["type"] == "Close"
    attrs = r["sessionState"]["sessionAttributes"]
    assert attrs["Tool"] == "EscalateEmergency" and attrs["escalation_type"] == "EMERGENCY"


@pytest.mark.parametrize("text", [
    "I need a brake inspection", "how much are new brake pads", "can you check my steering alignment",
    "book an AC service", "my car makes a noise when I brake", "is a fire extinguisher included",
])
def test_non_emergencies_go_to_agent(bridge, monkeypatch, text):
    monkeypatch.setattr(bridge, "invoke_runtime", lambda *a, **k: {"tool": "Continue", "message": "Sure."})
    r = bridge.handler(lex_event(text), None)
    assert r["sessionState"]["dialogAction"]["type"] == "ElicitIntent"
    assert "Tool" not in r["sessionState"]["sessionAttributes"]


def test_lex_emergency_intent_escalates(bridge, monkeypatch):
    monkeypatch.setattr(bridge, "invoke_runtime", lambda *a, **k: pytest.fail("runtime must not be called"))
    event = lex_event("emergency", intent="EmergencyEscalation")
    event["interpretations"][0]["nluConfidence"] = 0.95
    r = bridge.handler(event, None)
    assert r["sessionState"]["sessionAttributes"]["Tool"] == "EscalateEmergency"


def test_speak_to_agent_is_deterministic(bridge, monkeypatch):
    monkeypatch.setattr(bridge, "invoke_runtime", lambda *a, **k: pytest.fail("runtime must not be called"))
    r = bridge.handler(lex_event("agent please", intent="SpeakToAgent"), None)
    assert r["sessionState"]["sessionAttributes"]["Tool"] == "Escalate"


def test_runtime_failure_fails_safe_to_human(bridge, monkeypatch):
    def boom(*a, **k):
        raise bridge.RuntimeInvokeError("HTTP 500")
    monkeypatch.setattr(bridge, "invoke_runtime", boom)
    r = bridge.handler(lex_event("book an oil change"), None)
    attrs = r["sessionState"]["sessionAttributes"]
    assert attrs["Tool"] == "Escalate" and "unavailable" in attrs["escalation_reason"]


@pytest.mark.parametrize("tool,expected", [("Complete", "Complete"), ("Escalate", "Escalate"),
                                           ("EscalateEmergency", "EscalateEmergency"), ("weird", "Escalate")])
def test_agent_result_maps_to_flow_tool(bridge, monkeypatch, tool, expected):
    monkeypatch.setattr(bridge, "invoke_runtime", lambda *a, **k: {"tool": tool, "message": "ok", "intent": "book_service",
                                                                   "summary": "s", "escalation_reason": "r"})
    r = bridge.handler(lex_event("hello"), None)
    attrs = r["sessionState"]["sessionAttributes"]
    assert r["sessionState"]["dialogAction"]["type"] == "Close" and attrs["Tool"] == expected
    assert all(isinstance(v, str) for v in attrs.values()), "Lex session attributes must be strings"
