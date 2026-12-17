"""Agent loop tests with Bedrock, the MCP gateway and the session store replaced by fakes."""
import pytest

import agent as ag

TOOLS = [{"name": f"tools___{n}", "description": n, "inputSchema": {"type": "object", "properties": {
    "plate": {"type": "string"}, "contact_id": {"type": "string"}, "caller_phone": {"type": "string"}},
    "required": ["plate", "contact_id"]}}
    for n in ("verify_vehicle", "book_service", "log_call_outcome", "get_service_quote")]


class FakeMcp:
    def __init__(self, results=None, fail=False):
        self.calls, self.results, self.fail = [], results or {}, fail

    def list_tools(self):
        return TOOLS

    def call_tool(self, name, args, timeout_s=10):
        self.calls.append((name, args))
        if self.fail:
            raise ag.McpError("gateway down")
        return self.results.get(name.split("___")[-1], {"ok": True}), False


class FakeBedrock:
    def __init__(self, replies):
        self.replies, self.requests = list(replies), []

    def converse(self, messages, **kw):
        self.requests.append({"messages": [dict(m) for m in messages], **kw})
        reply = self.replies.pop(0)
        if isinstance(reply, Exception):
            raise reply
        return reply


def text(t):
    return {"output": {"message": {"role": "assistant", "content": [{"text": t}]}}, "stopReason": "end_turn",
            "usage": {"inputTokens": 100, "outputTokens": 20}}


def tool(name, args, tid="t1", say=""):
    content = ([{"text": say}] if say else []) + [{"toolUse": {"toolUseId": tid, "name": name, "input": args}}]
    return {"output": {"message": {"role": "assistant", "content": content}}, "stopReason": "tool_use",
            "usage": {"inputTokens": 100, "outputTokens": 20}}


@pytest.fixture
def env(monkeypatch):
    sessions, usage = {}, []
    monkeypatch.setenv("MODEL_ID", "test-model")
    monkeypatch.delenv("GUARDRAIL_ID", raising=False)
    monkeypatch.setattr(ag.store, "load_session", lambda sid: sessions.get(sid))
    monkeypatch.setattr(ag.store, "save_session", lambda sid, st: sessions.__setitem__(sid, st))
    monkeypatch.setattr(ag.store, "record_usage", lambda *a: usage.append(a) or 0.001)
    ag._tool_cache.update(specs=None, map=None, src=None)

    def setup(replies, mcp=None):
        fb, fm = FakeBedrock(replies), mcp or FakeMcp()
        monkeypatch.setattr(ag, "_bedrock", fb)
        monkeypatch.setattr(ag, "_mcp", fm)
        return fb, fm
    setup.sessions, setup.usage = sessions, usage
    return setup


def call(t, cid="c-1"):
    return ag.handle({"action": "turn", "contact_id": cid, "text": t,
                      "customer": {"name": "Reetwiz Amatya", "phone": "+6591234567"}})


def test_hidden_args_removed_from_model_schema(env):
    fb, _ = env([text("Hi")])
    call("hello")
    spec = next(t for t in fb.requests[0]["toolConfig"]["tools"] if t["toolSpec"]["name"] == "verify_vehicle")
    schema = spec["toolSpec"]["inputSchema"]["json"]
    assert set(schema["properties"]) == {"plate"} and schema["required"] == ["plate"]


def test_emergency_short_circuits_model(env):
    fb, _ = env([])
    r = call("my brakes failed on the PIE")
    assert r["tool"] == "EscalateEmergency" and fb.requests == []


def test_booking_blocked_until_vehicle_verified(env):
    fb, mcp = env([tool("book_service", {"plate": "SKA1234B", "service": "oil change"}), text("Let me verify first.")])
    r = call("book an oil change for SKA1234B")
    assert r["tool"] == "Continue"
    assert not any(n.endswith("book_service") for n, _ in mcp.calls)
    result = fb.requests[1]["messages"][-1]["content"][0]["toolResult"]
    assert result["status"] == "error" and "BLOCKED" in result["content"][0]["json"]["error"]


def test_booking_uses_requested_weekday_across_turns(env, monkeypatch):
    monkeypatch.setattr(ag, "local_now", lambda: ag.dt.datetime(2026, 12, 11, 15))
    booking = {"plate": "SKA1234B", "service": "OIL_CHANGE", "time": "10:00"}
    mcp = FakeMcp({"verify_vehicle": {"ok": True, "verified": True, "plate": "SKA1234B"}})
    _, mcp = env([tool("verify_vehicle", {"plate": "SKA1234B"}), text("Which day?"),
                  text("Tuesday the fifteenth at ten?"), tool("book_service", {**booking, "date": "2026-12-17"}),
                  text("Please confirm Tuesday the fifteenth."), tool("book_service", {**booking, "date": "2026-12-15"}),
                  text("Booked.")], mcp)
    call("Book an oil change for SKA1234B")
    call("Next Tuesday at 10 AM please")
    call("Yes, that's correct")
    assert not any(name.endswith("book_service") for name, _ in mcp.calls)
    call("Yes, Tuesday the fifteenth")
    assert [args["date"] for name, args in mcp.calls if name.endswith("book_service")] == ["2026-12-15"]


def test_evaluation_rejects_wrong_slot_and_other_contacts():
    from conftest import load_module
    runner = object.__new__(load_module("eval_runner", "eval/run_eval.py").Runner)
    check = {"type": "appointment_created", "plate": "SKA1234B", "next_weekday": 1, "time": "10:00"}
    started = "2026-12-11T05:00:00+00:00"
    row = {"created_at": started, "status": "BOOKED", "contact_id": "demo", "slot": "2026-12-17T10:00"}
    runner.appointments_for = lambda plate: [row, {**row, "contact_id": "unrelated", "slot": "2026-12-15T10:00"}]
    assert not runner.check_db(check, started, "demo")[0]
    row["slot"] = "2026-12-15T10:00"
    assert runner.check_db(check, started, "demo")[0]


def test_booking_allowed_after_verification_and_ids_injected(env):
    mcp = FakeMcp({"verify_vehicle": {"ok": True, "verified": True, "plate": "SKA1234B"}})
    env([tool("verify_vehicle", {"plate": "ska 1234 b", "caller_phone": "+6500000000"}),
         tool("book_service", {"plate": "SKA1234B"}, tid="t2"), text("Booked.")], mcp)
    call("book SKA1234B")
    (n1, a1), (n2, a2) = mcp.calls
    assert n1 == "tools___verify_vehicle" and a1["caller_phone"] == "+6591234567" and a1["contact_id"] == "c-1"
    assert n2 == "tools___book_service"


def test_verification_persists_across_turns(env):
    mcp = FakeMcp({"verify_vehicle": {"ok": True, "verified": True, "plate": "SKA1234B"}})
    env([tool("verify_vehicle", {"plate": "SKA1234B"}), text("Verified."),
         tool("book_service", {"plate": "SKA1234B"}, tid="t2"), text("Booked.")], mcp)
    call("check SKA1234B")
    call("book it for tomorrow")
    assert [n for n, _ in mcp.calls][-1] == "tools___book_service"


@pytest.mark.parametrize("control,flow_tool", [("end_call", "Complete"), ("escalate_to_human", "Escalate"),
                                                ("escalate_emergency", "EscalateEmergency")])
def test_control_tools_map_to_flow_and_log_outcome(env, control, flow_tool):
    _, mcp = env([tool(control, {"reason": "r", "summary": "s", "intent": "book_service"}, say="One moment.")])
    r = call("that's all")
    assert r["tool"] == flow_tool
    assert any(n.endswith("log_call_outcome") for n, _ in mcp.calls)


def test_model_error_escalates_and_keeps_history_valid(env):
    env([RuntimeError("ThrottlingException")])
    r = call("what does a major service include")
    assert r["tool"] == "Escalate" and "model error" in r["escalation_reason"]
    msgs = env.sessions["c-1"]["messages"]
    assert msgs[-1]["role"] == "user" and all("toolUse" not in b for m in msgs for b in m["content"])


def test_gateway_outage_reported_to_model_as_tool_error(env):
    fb, _ = env([tool("get_service_quote", {"plate": "x"}), text("The system is down, let me transfer you.")],
                FakeMcp(fail=False))
    ag._mcp.fail = True
    call("how much is an oil change")
    result = fb.requests[1]["messages"][-1]["content"][0]["toolResult"]
    assert result["status"] == "error" and "unavailable" in result["content"][0]["json"]["error"]
    assert env.sessions["c-1"]["tool_failures"] == 1


def test_guardrail_block_is_recorded(env, monkeypatch):
    monkeypatch.setenv("GUARDRAIL_ID", "gr-1")
    resp = text("Sorry, I can't help with that.")
    resp["stopReason"] = "guardrail_intervened"
    fb, _ = env([resp])
    r = call("how do I replace my own brake pads")
    assert r["guardrail_blocked"] is True and fb.requests[0]["guardrailConfig"]["guardrailIdentifier"] == "gr-1"
    assert "guardContent" in fb.requests[0]["messages"][-1]["content"][0]
    stored = env.sessions["c-1"]["messages"]
    assert all("guardContent" not in b for m in stored for b in m["content"])
    assert env.usage[-1][-1] is True


def test_too_many_rounds_escalates(env):
    env([tool("get_service_quote", {}, tid=f"t{i}") for i in range(ag.MAX_TOOL_ROUNDS)])
    assert call("loop")["tool"] == "Escalate"


def test_greet_personalised(env):
    env([])
    r = ag.handle({"action": "greet", "contact_id": "c-9", "customer": {"name": "Reetwiz Amatya"}, "after_hours": "true"})
    assert r["message"].startswith("Hi Reetwiz") and "closed" in r["message"] and r["tool"] == "Continue"
