"""Lex V2 fulfillment code hook: the bridge between Amazon Lex and the AUTOAI agent on AgentCore Runtime.

Responsibilities:
  * Deterministic safety rule: brake failure, loss of steering, uncontrolled
    acceleration, or a vehicle fire ends the dialog IMMEDIATELY with
    Tool=EscalateEmergency, without collecting more information and without calling the LLM.
  * A "speak to a person" request is escalated deterministically.
  * Every other utterance goes to the AgentCore Runtime container, which runs
    the agent loop, the system prompt, the guardrail, and MCP tool calls.
  * Maps the agent result to Lex: ElicitIntent (keep talking) or Close with the
    session attribute Tool = Complete | Escalate | EscalateEmergency. The Connect
    flow branches on that attribute.
"""
import os
import re
import time

from dw_common import RuntimeInvokeError, invoke_runtime, log

os.environ.setdefault("DW_COMPONENT", "lex_bridge")

EMERGENCY_PATTERNS = [
    r"\bbrakes?\b[^.?!]{0,30}\b(fail\w*|gone|not working|stopped working|went out|give out|gave out|don'?t work|aren'?t working|won'?t work|isn'?t working|not responding)",
    r"\b(no|lost( my| the)?|losing( my| the)?|without)\s+brakes?\b",
    r"\bbrake failure\b",
    r"\b(lost|loss of|losing|lose)\s+(my |the |all )?(power )?steering\b",
    r"\bsteering\b[^.?!]{0,25}\b(fail\w*|gone|locked|lock(ed)? up|not responding|stopped working|not working|won'?t turn|doesn'?t turn)",
    r"\bcan'?t (steer|turn the wheel)\b",
    r"\b(uncontrolled|unintended|sudden(ly)?|runaway|unintentional)\s+accelerat\w*",
    r"\baccelerat\w*\b[^.?!]{0,30}\b(on its own|by itself|uncontroll\w*|won'?t stop|can'?t stop|stuck)",
    r"\b(gas|accelerator|throttle)( pedal)?\b[^.?!]{0,15}\bstuck\b",
    r"\b(car|vehicle|engine|bonnet|hood|truck|van)\b[^.?!]{0,25}\b(on fire|caught fire|catching fire|burning|in flames)",
    r"\b(fire|flames)\b[^.?!]{0,30}\b(car|vehicle|engine|bonnet|hood|dashboard)\b",
    r"\bsmoke\b[^.?!]{0,20}\b(pouring|billowing)\b",
]
EMERGENCY_RE = re.compile("|".join(f"(?:{p})" for p in EMERGENCY_PATTERNS), re.IGNORECASE)

EMERGENCY_MESSAGE = (
    "This sounds like a safety emergency. I am connecting you to our emergency team right now. "
    "If you are still driving, put your hazard lights on and, only if it is safe, move off the road. "
    "If anyone is in danger or there is a fire, leave the vehicle and call emergency services."
)
HANDOFF_MESSAGE = "Of course. I'm connecting you with a DriveWell service advisor now."
FAILSAFE_MESSAGE = "I'm sorry, I'm having trouble right now. Let me connect you with a service advisor."
MAX_MSG = 900


def is_emergency(text):
    return bool(text) and bool(EMERGENCY_RE.search(text))


def _str_attrs(attrs):
    return {k: ("" if v is None else str(v))[:1000] for k, v in (attrs or {}).items()}


def _message(text):
    return [{"contentType": "PlainText", "content": (text or "...")[:MAX_MSG]}]


def elicit(attrs, text):
    return {"sessionState": {"dialogAction": {"type": "ElicitIntent"}, "sessionAttributes": _str_attrs(attrs)},
            "messages": _message(text)}


def close(event, attrs, text, tool, reason="", intent_label="", summary=""):
    attrs = dict(attrs)
    attrs.update({"Tool": tool, "escalation_reason": reason or attrs.get("escalation_reason", ""),
                  "intent": intent_label or attrs.get("intent", "") or "general_enquiry",
                  "summary": (summary or attrs.get("summary", ""))[:500],
                  "escalation_type": {"EscalateEmergency": "EMERGENCY", "Escalate": "STANDARD"}.get(tool, "NONE")})
    intent_name = (event.get("sessionState", {}).get("intent") or {}).get("name", "FallbackIntent")
    return {"sessionState": {"dialogAction": {"type": "Close"},
                             "intent": {"name": intent_name, "state": "Fulfilled"},
                             "sessionAttributes": _str_attrs(attrs)},
            "messages": _message(text)}


def handler(event, context):
    started = time.time()
    state = event.get("sessionState", {}) or {}
    attrs = dict(state.get("sessionAttributes") or {})
    lex_intent = (state.get("intent") or {}).get("name", "FallbackIntent")
    text = (event.get("inputTranscript") or "").strip()
    contact_id = attrs.get("contact_id") or event.get("sessionId") or "unknown"
    attrs["contact_id"] = contact_id
    attrs["turns"] = str(int(attrs.get("turns", "0") or 0) + 1)
    log("lex_turn", contact_id=contact_id, lex_intent=lex_intent, transcript=text,
        confidence=(event.get("interpretations") or [{}])[0].get("nluConfidence"))

    if lex_intent == "EmergencyEscalation" or is_emergency(text):
        log("emergency_detected", contact_id=contact_id, lex_intent=lex_intent, transcript=text)
        return close(event, attrs, EMERGENCY_MESSAGE, "EscalateEmergency",
                     reason=f"Safety emergency reported by caller: \"{text[:200]}\"",
                     intent_label="EmergencyEscalation", summary=f"Caller said: {text[:300]}")

    if lex_intent == "SpeakToAgent":
        return close(event, attrs, HANDOFF_MESSAGE, "Escalate",
                     reason="Caller asked to speak with a human advisor",
                     intent_label=attrs.get("intent") or "SpeakToAgent")

    payload = {
        "action": "turn", "contact_id": contact_id, "text": text, "lex_intent": lex_intent,
        "customer": {"name": attrs.get("customer_name", ""), "phone": attrs.get("customer_phone", ""),
                     "customer_id": attrs.get("customer_id", "")},
        "after_hours": attrs.get("after_hours", "false"),
    }
    try:
        result = invoke_runtime(os.environ["AGENT_RUNTIME_ARN"], payload, contact_id,
                                timeout_s=float(os.environ.get("RUNTIME_TIMEOUT_SECONDS", "22")))
    except (RuntimeInvokeError, KeyError) as exc:
        log("runtime_error", contact_id=contact_id, error=str(exc), latency_ms=int((time.time() - started) * 1000))
        return close(event, attrs, FAILSAFE_MESSAGE, "Escalate",
                     reason=f"AUTOAI runtime unavailable ({type(exc).__name__})", intent_label=lex_intent,
                     summary=f"Last caller utterance: {text[:300]}")

    tool = result.get("tool", "Continue")
    message = result.get("message") or "Sorry, could you say that again?"
    for key in ("customer_name", "intent"):
        if result.get(key):
            attrs[key] = str(result[key])
    log("bridge_result", contact_id=contact_id, tool=tool, latency_ms=int((time.time() - started) * 1000))

    if tool == "Continue":
        return elicit(attrs, message)
    if tool not in ("Complete", "Escalate", "EscalateEmergency"):
        tool = "Escalate"
    return close(event, attrs, message, tool, reason=result.get("escalation_reason", ""),
                 intent_label=result.get("intent", lex_intent), summary=result.get("summary", ""))
