"""Connect flow Lambda: runs once at the start of every call.

1. Identifies the caller by ANI. Falls back to DEMO_CALLER_PHONE when there is
   no usable caller ID, or when the caller ID is one of this instance's own
   numbers (SELF_TEST_NUMBERS) - i.e. a test call dialled from the CCP softphone.
2. Asks the AUTOAI runtime for the first-turn greeting (by name). This also
   pre-warms the runtime microVM for this contact.
   A static greeting is the fallback if the runtime is slow.
Returns a flat string map (Connect ResponseValidation STRING_MAP).
"""
import os
import time

import boto3

from dw_common import RuntimeInvokeError, invoke_runtime, log

os.environ.setdefault("DW_COMPONENT", "session_init")
_table = None


def _customers():
    global _table
    if _table is None:
        _table = boto3.resource("dynamodb").Table(os.environ["CUSTOMERS_TABLE"])
    return _table


def static_greeting(name, after_hours):
    hello = f"Hi {name.split()[0]}, welcome back to DriveWell Auto." if name else "Hello, and welcome to DriveWell Auto."
    hours = " Our workshop is closed right now, but I can still help with most requests." if after_hours else ""
    return f"{hello}{hours} I'm AUTOAI, your virtual service assistant. How can I help you today?"


def handler(event, context):
    started = time.time()
    data = (event or {}).get("Details", {}).get("ContactData", {}) or {}
    params = (event or {}).get("Details", {}).get("Parameters", {}) or {}
    contact_id = data.get("ContactId", "unknown")
    phone = ((data.get("CustomerEndpoint") or {}).get("Address") or "").strip()
    used_demo = False
    self_numbers = {n.strip() for n in os.environ.get("SELF_TEST_NUMBERS", "").split(",") if n.strip()}
    if not phone.startswith("+") or phone in self_numbers:
        phone, used_demo = os.environ.get("DEMO_CALLER_PHONE", ""), True
    after_hours = str(params.get("after_hours", "false")).lower() == "true"

    customer = {}
    if phone:
        try:
            customer = _customers().get_item(Key={"phone": phone}).get("Item") or {}
        except Exception as exc:  # noqa: BLE001 - never fail the call flow on a lookup error
            log("customer_lookup_error", contact_id=contact_id, error=str(exc))
    name = str(customer.get("name", ""))

    greeting, source = None, "runtime"
    arn = os.environ.get("AGENT_RUNTIME_ARN")
    if arn:
        try:
            resp = invoke_runtime(arn, {"action": "greet", "contact_id": contact_id,
                                        "customer": {"name": name, "phone": phone,
                                                     "customer_id": str(customer.get("customer_id", ""))},
                                        "after_hours": str(after_hours).lower()},
                                  contact_id, timeout_s=float(os.environ.get("GREETING_TIMEOUT_SECONDS", "5")))
            greeting = resp.get("message")
        except RuntimeInvokeError as exc:
            log("greeting_runtime_error", contact_id=contact_id, error=str(exc))
    if not greeting:
        greeting, source = static_greeting(name, after_hours), "static_fallback"

    result = {
        "customer_name": name, "customer_phone": phone, "customer_id": str(customer.get("customer_id", "")),
        "caller_known": "true" if name else "false", "demo_caller": str(used_demo).lower(),
        "greeting": greeting[:900], "greeting_source": source,
    }
    log("session_init", contact_id=contact_id, latency_ms=int((time.time() - started) * 1000), **result)
    return result
