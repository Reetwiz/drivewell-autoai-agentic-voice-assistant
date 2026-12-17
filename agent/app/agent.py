"""AUTOAI agent loop: Claude Haiku (Bedrock Converse) with a Bedrock Guardrail
and MCP tools from AgentCore Gateway, plus deterministic code guards."""
import datetime as dt
import json
import os
import threading
import time

import boto3
from botocore.config import Config

import rules
import store
from mcp_client import McpClient, McpError
from prompts import EMERGENCY_MESSAGE, ESCALATION_MESSAGE, GOODBYE_MESSAGE, SYSTEM_PROMPT_TEMPLATE

REGION = os.environ.get("DW_REGION") or os.environ.get("AWS_REGION", "ap-southeast-1")
MAX_TOOL_ROUNDS = int(os.environ.get("MAX_TOOL_ROUNDS", "6"))
DEADLINE_S = float(os.environ.get("AGENT_DEADLINE_SECONDS", "17"))
MAX_HISTORY = 40
HIDDEN_ARGS = {"contact_id", "caller_phone"}
BLOCKED_FALLBACK = ("Sorry, that's not something I can help with. I can help with bookings, repair status, "
                    "quotes, warranty, recalls and our policies.")

_bedrock = boto3.client("bedrock-runtime", region_name=REGION, config=Config(
    connect_timeout=3, read_timeout=15, retries={"max_attempts": 2, "mode": "standard"}))
_mcp = McpClient(os.environ.get("GATEWAY_URL", "https://gateway.invalid/mcp"), REGION)

CONTROL_TOOLS = [
    {"toolSpec": {"name": "escalate_to_human",
                  "description": "Transfer the caller to a human service advisor. A Connect Case is created automatically from these fields.",
                  "inputSchema": {"json": {"type": "object", "properties": {
                      "reason": {"type": "string", "description": "Why a human is needed (one sentence)."},
                      "intent": {"type": "string", "description": "Caller's goal, e.g. book_service, warranty_question, complaint."},
                      "summary": {"type": "string", "description": "What has been done so far, for the advisor (max 2 sentences)."}},
                      "required": ["reason", "intent", "summary"]}}}},
    {"toolSpec": {"name": "escalate_emergency",
                  "description": "IMMEDIATELY transfer to the emergency team for brake failure, loss of steering, uncontrolled acceleration or vehicle fire. Call with no other questions.",
                  "inputSchema": {"json": {"type": "object", "properties": {
                      "reason": {"type": "string", "description": "The emergency the caller described."}},
                      "required": ["reason"]}}}},
    {"toolSpec": {"name": "end_call",
                  "description": "End the call politely when the caller has nothing else. Call log_call_outcome first.",
                  "inputSchema": {"json": {"type": "object", "properties": {
                      "summary": {"type": "string", "description": "One-sentence summary of the call."}}}}}},
]
CONTROL_NAMES = {t["toolSpec"]["name"] for t in CONTROL_TOOLS}


def log(event, **fields):
    print(json.dumps({"event": event, "component": "agent", "ts": round(time.time(), 3), **fields}, default=str), flush=True)


def local_now():
    offset = int(os.environ.get("BUSINESS_UTC_OFFSET_MINUTES", "480"))
    return dt.datetime.now(dt.timezone.utc).replace(tzinfo=None) + dt.timedelta(minutes=offset)


# ------------------------------------------------------------------ tools
_tool_cache = {"specs": None, "map": None}
_tool_lock = threading.Lock()


def gateway_tools():
    """Return (bedrock_tool_specs, short_name -> gateway tool name)."""
    with _tool_lock:
        tools = _mcp.list_tools()
        if _tool_cache["specs"] is not None and _tool_cache.get("src") is tools:
            return _tool_cache["specs"], _tool_cache["map"]
        specs, mapping = [], {}
        for t in tools:
            full = t["name"]
            short = full.split("___")[-1]
            schema = json.loads(json.dumps(t.get("inputSchema") or {"type": "object", "properties": {}}))
            schema.setdefault("type", "object")
            props = schema.get("properties") or {}
            for hidden in HIDDEN_ARGS:
                props.pop(hidden, None)
            schema["properties"] = props
            if "required" in schema:
                schema["required"] = [r for r in schema["required"] if r not in HIDDEN_ARGS]
                if not schema["required"]:
                    schema.pop("required")
            mapping[short] = full
            specs.append({"toolSpec": {"name": short, "description": (t.get("description") or short)[:1000],
                                       "inputSchema": {"json": schema}}})
        _tool_cache.update(specs=specs, map=mapping, src=tools)
        return specs, mapping


def warm_tools():
    try:
        gateway_tools()
    except Exception as exc:  # noqa: BLE001
        log("tool_warm_failed", error=str(exc))


def call_gateway_tool(name, args, state, contact_id):
    _, mapping = gateway_tools()
    if name not in mapping:
        return {"ok": False, "error": f"Unknown tool {name}."}, "error"
    if name == "book_service":
        plate = rules.normalize_plate(args.get("plate"))
        if plate not in state["verified_plates"]:
            log("guard_blocked_booking", contact_id=contact_id, plate=plate)
            return {"ok": False, "error": "BLOCKED: vehicle not verified. Call verify_vehicle with this plate first "
                                          "and only book if it returns verified=true."}, "error"
        requested_date = state.get("requested_booking_date")
        if requested_date and args.get("date") != requested_date:
            log("guard_blocked_booking_date", contact_id=contact_id, requested_date=requested_date)
            return {"ok": False, "error": f"Caller requested {requested_date}. No booking was made. Read back the correct slot and ask for confirmation."}, "error"
    call_args = {k: v for k, v in (args or {}).items() if k not in HIDDEN_ARGS}
    call_args["contact_id"] = contact_id
    if name == "verify_vehicle" and state["customer"].get("phone"):
        call_args["caller_phone"] = state["customer"]["phone"]
    started = time.time()
    try:
        payload, is_error = _mcp.call_tool(mapping[name], call_args, timeout_s=10)
    except McpError as exc:
        payload, is_error = {"ok": False, "error": f"The {name} system is temporarily unavailable.", "detail": str(exc)[:200]}, True
    if is_error:
        state["tool_failures"] = state.get("tool_failures", 0) + 1
        payload.setdefault("ok", False)
    if name == "verify_vehicle" and payload.get("verified") is True and payload.get("plate"):
        if payload["plate"] not in state["verified_plates"]:
            state["verified_plates"].append(payload["plate"])
    if name == "log_call_outcome" and not is_error:
        state["outcome_logged"] = True
    log("tool_result", contact_id=contact_id, tool=name, is_error=is_error,
        latency_ms=int((time.time() - started) * 1000), result=payload)
    failed = is_error or payload.get("ok") is False
    if name == "book_service" and not failed:
        state.pop("requested_booking_date", None)
    return payload, "error" if failed else "success"


# ------------------------------------------------------------------ state
def new_state(customer, after_hours="false"):
    return {"messages": [], "verified_plates": [], "customer": {
        "name": (customer or {}).get("name", ""), "phone": (customer or {}).get("phone", ""),
        "customer_id": (customer or {}).get("customer_id", "")},
        "after_hours": str(after_hours).lower(), "outcome_logged": False, "tool_failures": 0, "last_intent": ""}


def _plain_history(messages):
    """guardContent is only for the newest user turn; store it as plain text."""
    out = []
    for m in messages:
        content = []
        for block in m["content"]:
            if "guardContent" in block:
                content.append({"text": block["guardContent"]["text"]["text"]})
            else:
                content.append(block)
        out.append({"role": m["role"], "content": content})
    if len(out) > MAX_HISTORY:
        out = out[-MAX_HISTORY:]
        while out and not (out[0]["role"] == "user" and all("text" in b for b in out[0]["content"])):
            out.pop(0)
    return out


def _system_prompt(state):
    now = local_now()
    cust = state["customer"]
    caller = (f"{cust['name']} (phone {cust['phone']}) - identified by phone number; still verify any vehicle by plate."
              if cust.get("name") else "Unknown caller - ask for their name when needed.")
    prompt = SYSTEM_PROMPT_TEMPLATE.format(
        today_long=now.strftime("%A %d %B %Y"), today_iso=now.strftime("%Y-%m-%d"),
        now_time=now.strftime("%I:%M %p").lstrip("0"), caller_line=caller,
        after_hours="yes - the workshop is closed now; human advisors call back next business day" if state["after_hours"] == "true" else "no")
    if state.get("requested_booking_date"):
        date = dt.date.fromisoformat(state["requested_booking_date"])
        prompt += (f"\nAUTHORITATIVE BOOKING DATE: {date.strftime('%A %d %B %Y')} = {date.isoformat()}. "
                   "This is already calculated from the caller's words. Do not recalculate it, dispute it, or offer another date. "
                   "Read back this full date with the requested time, plate and service. After the caller confirms, call book_service with this exact ISO date.")
    return prompt


def greeting_text(name, after_hours):
    first = (name or "").split()[0] if name else ""
    hello = f"Hi {first}, welcome back to DriveWell Auto." if first else "Hello, and welcome to DriveWell Auto."
    closed = " Our workshop is closed right now, but I can still help with most requests." if str(after_hours).lower() == "true" else ""
    return f"{hello}{closed} I'm AUTOAI, your virtual service assistant. How can I help you today?"


def greet(payload):
    contact_id = payload.get("contact_id") or "unknown"
    customer = payload.get("customer") or {}
    state = new_state(customer, payload.get("after_hours", "false"))
    try:
        store.save_session(contact_id, state)
    except Exception as exc:  # noqa: BLE001
        log("session_save_failed", contact_id=contact_id, error=str(exc))
    threading.Thread(target=warm_tools, daemon=True).start()
    message = greeting_text(customer.get("name"), payload.get("after_hours"))
    log("greet", contact_id=contact_id, customer_name=customer.get("name", ""), message=message)
    return {"message": message, "tool": "Continue", "customer_name": customer.get("name", "")}


# ------------------------------------------------------------------ turn
def _auto_log_outcome(state, contact_id, outcome, intent, summary):
    if state.get("outcome_logged"):
        return
    try:
        call_gateway_tool("log_call_outcome", {"outcome": outcome, "intent": intent or "unknown",
                                               "summary": summary or "", "resolved": "false" if "escalat" in outcome else "true"},
                          state, contact_id)
    except Exception as exc:  # noqa: BLE001
        log("auto_log_failed", contact_id=contact_id, error=str(exc))


def turn(payload):
    started = time.time()
    contact_id = payload.get("contact_id") or "unknown"
    text = (payload.get("text") or "").strip()
    try:
        state = store.load_session(contact_id)
    except Exception as exc:  # noqa: BLE001
        log("session_load_failed", contact_id=contact_id, error=str(exc))
        state = None
    state = state or new_state(payload.get("customer"), payload.get("after_hours", "false"))
    if payload.get("customer", {}).get("name") and not state["customer"].get("name"):
        state["customer"].update({k: v for k, v in payload["customer"].items() if v})
    lex_intent = payload.get("lex_intent") or ""
    if lex_intent and lex_intent != "FallbackIntent":
        state["last_intent"] = lex_intent
    log("turn_start", contact_id=contact_id, text=text, lex_intent=lex_intent)

    if not text:
        return {"message": "Sorry, I didn't catch that. How can I help you today?", "tool": "Continue"}

    if rules.is_emergency(text):
        log("emergency_detected", contact_id=contact_id, text=text, source="agent_rule")
        _auto_log_outcome(state, contact_id, "emergency_escalation", "EmergencyEscalation", text[:200])
        try:
            store.save_session(contact_id, state)
        except Exception as exc:  # noqa: BLE001 - never delay an emergency transfer
            log("session_save_failed", contact_id=contact_id, error=str(exc))
        return {"message": EMERGENCY_MESSAGE, "tool": "EscalateEmergency", "intent": "EmergencyEscalation",
                "escalation_reason": f"Safety emergency reported: {text[:200]}", "summary": f"Caller said: {text[:300]}",
                "customer_name": state["customer"].get("name", "")}

    requested_date = rules.next_weekday_date(text, local_now().date())
    if requested_date:
        state["requested_booking_date"] = requested_date
    messages = list(state["messages"])
    user_block = {"guardContent": {"text": {"text": text}}} if os.environ.get("GUARDRAIL_ID") else {"text": text}
    if messages and messages[-1]["role"] == "user":
        messages[-1] = {"role": "user", "content": list(messages[-1]["content"]) + [user_block]}
    else:
        messages.append({"role": "user", "content": [user_block]})

    tokens_in = tokens_out = 0
    final_text, control, control_args, blocked = "", None, {}, False
    try:
        specs, _ = gateway_tools()
        kwargs = {"modelId": os.environ["MODEL_ID"], "system": [{"text": _system_prompt(state)}],
                  "toolConfig": {"tools": specs + CONTROL_TOOLS},
                  "inferenceConfig": {"maxTokens": int(os.environ.get("MAX_TOKENS", "400")), "temperature": 0.2}}
        if os.environ.get("GUARDRAIL_ID"):
            kwargs["guardrailConfig"] = {"guardrailIdentifier": os.environ["GUARDRAIL_ID"],
                                         "guardrailVersion": os.environ.get("GUARDRAIL_VERSION", "DRAFT"), "trace": "disabled"}
        for round_no in range(MAX_TOOL_ROUNDS):
            if time.time() - started > DEADLINE_S:
                control, control_args = "escalate_to_human", {"reason": "AUTOAI took too long to respond", "summary": text[:200]}
                break
            resp = _bedrock.converse(messages=messages, **kwargs)
            usage = resp.get("usage", {})
            tokens_in += usage.get("inputTokens", 0)
            tokens_out += usage.get("outputTokens", 0)
            msg = resp["output"]["message"]
            stop = resp.get("stopReason")
            texts = " ".join(b["text"] for b in msg.get("content", []) if "text" in b).strip()
            if not msg.get("content"):
                msg = {"role": "assistant", "content": [{"text": texts or "..."}]}
            messages.append(msg)
            if stop == "guardrail_intervened":
                blocked, final_text = True, texts or BLOCKED_FALLBACK
                log("guardrail_blocked", contact_id=contact_id, text=text, response=final_text)
                break
            if stop != "tool_use":
                final_text = texts
                break
            results = []
            for block in msg["content"]:
                if "toolUse" not in block:
                    continue
                tu = block["toolUse"]
                name, args = tu["name"], tu.get("input") or {}
                log("tool_call", contact_id=contact_id, tool=name, args=args, round=round_no)
                if name in CONTROL_NAMES:
                    control, control_args = name, args
                    result, status = {"ok": True}, "success"
                else:
                    result, status = call_gateway_tool(name, args, state, contact_id)
                results.append({"toolResult": {"toolUseId": tu["toolUseId"], "content": [{"json": result}], "status": status}})
            messages.append({"role": "user", "content": results})
            if control:
                final_text = texts
                break
        else:
            control, control_args = "escalate_to_human", {"reason": "Request needed too many steps", "summary": text[:200]}
    except Exception as exc:  # noqa: BLE001 - Bedrock throttling, gateway outage etc. must not drop the call
        kind = "gateway_error" if isinstance(exc, McpError) else "model_error"
        log(kind, contact_id=contact_id, error=f"{type(exc).__name__}: {exc}")
        reason = "Tool gateway unavailable" if kind == "gateway_error" else f"AUTOAI model error ({type(exc).__name__})"
        control, control_args, final_text = "escalate_to_human", {"reason": reason, "summary": text[:200]}, ""
        # Drop any half-finished toolUse/toolResult exchange so the stored history stays valid for Converse.
        messages = list(state["messages"]) + [{"role": "user", "content": [{"text": text}]}]
        if len(messages) > 1 and messages[-2]["role"] == "user":
            messages = messages[:-2] + [{"role": "user", "content": list(messages[-2]["content"]) + [{"text": text}]}]

    intent = control_args.get("intent") or state.get("last_intent") or lex_intent or "general_enquiry"
    result = {"tool": "Continue", "message": rules.speakable(final_text) or "Sorry, could you say that again?",
              "intent": intent, "customer_name": state["customer"].get("name", "")}
    if control == "escalate_emergency":
        _auto_log_outcome(state, contact_id, "emergency_escalation", "EmergencyEscalation", control_args.get("reason"))
        result.update(tool="EscalateEmergency", message=EMERGENCY_MESSAGE, intent="EmergencyEscalation",
                      escalation_reason=f"Safety emergency: {control_args.get('reason', text)[:200]}",
                      summary=f"Caller said: {text[:300]}")
    elif control == "escalate_to_human":
        _auto_log_outcome(state, contact_id, "escalated_to_human", intent, control_args.get("summary"))
        result.update(tool="Escalate", message=rules.speakable(final_text) or ESCALATION_MESSAGE,
                      escalation_reason=str(control_args.get("reason") or "Caller needs a service advisor")[:300],
                      summary=str(control_args.get("summary") or "")[:500])
    elif control == "end_call":
        _auto_log_outcome(state, contact_id, "resolved", intent, control_args.get("summary"))
        result.update(tool="Complete", message=rules.speakable(final_text) or GOODBYE_MESSAGE,
                      summary=str(control_args.get("summary") or "")[:500])

    state["messages"] = _plain_history(messages)
    try:
        store.save_session(contact_id, state)
    except Exception as exc:  # noqa: BLE001
        log("session_save_failed", contact_id=contact_id, error=str(exc))
    latency_ms = int((time.time() - started) * 1000)
    cost = store.record_usage(contact_id, os.environ.get("MODEL_ID", ""), tokens_in, tokens_out, latency_ms, blocked)
    log("turn_end", contact_id=contact_id, tool=result["tool"], message=result["message"], input_tokens=tokens_in,
        output_tokens=tokens_out, turn_cost_usd=round(cost, 6), latency_ms=latency_ms, guardrail_blocked=blocked,
        verified_plates=state["verified_plates"])
    result["guardrail_blocked"] = blocked
    return result


def handle(payload):
    action = (payload or {}).get("action", "turn")
    if action == "greet":
        return greet(payload)
    return turn(payload)
