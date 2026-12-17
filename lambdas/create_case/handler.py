"""Connect flow Lambda: auto-creates an Amazon Connect Case on EVERY escalation
(standard, emergency, or system failure). The case records the customer name,
intent, and escalation reason, and is linked to the contact so the advisor sees
the call on the case.

The flow passes values from the Lex session as Lambda parameters. Every field
falls back to a non-empty default because the template marks them required.
Returns a flat string map. On an API error it returns case_status=failed instead
of raising, so the caller is never dropped.
"""
import os
import time

import boto3

from dw_common import log

os.environ.setdefault("DW_COMPONENT", "create_case")
_cases = None


def _client():
    global _cases
    if _cases is None:
        _cases = boto3.client("connectcases")
    return _cases


def _val(*candidates, default):
    for c in candidates:
        if c is not None and str(c).strip():
            return str(c).strip()
    return default


def build_fields(params, attrs):
    name = _val(params.get("customer_name"), attrs.get("customer_name"), default="Unknown caller")
    intent = _val(params.get("intent"), attrs.get("intent"), default="unknown")
    reason = _val(params.get("escalation_reason"), attrs.get("escalation_reason"), default="Escalated by contact flow")
    esc_type = _val(params.get("escalation_type"), attrs.get("escalation_type"), default="STANDARD").upper()
    phone = _val(params.get("customer_phone"), attrs.get("customer_phone"), default="unknown")
    summary = _val(params.get("summary"), attrs.get("summary"), default=reason)
    title = f"[{esc_type}] {name} - {intent}"[:300]
    env = os.environ
    fields = [
        {"id": "title", "value": {"stringValue": title}},
        {"id": "summary", "value": {"stringValue": f"Reason: {reason}\nSummary: {summary}"[:1500]}},
        {"id": env["FIELD_CUSTOMER_NAME"], "value": {"stringValue": name[:500]}},
        {"id": env["FIELD_INTENT"], "value": {"stringValue": intent[:500]}},
        {"id": env["FIELD_ESCALATION_REASON"], "value": {"stringValue": reason[:1000]}},
        {"id": env["FIELD_ESCALATION_TYPE"], "value": {"stringValue": esc_type[:50]}},
        {"id": env["FIELD_CUSTOMER_PHONE"], "value": {"stringValue": phone[:50]}},
    ]
    return fields, {"customer_name": name, "intent": intent, "escalation_reason": reason, "escalation_type": esc_type}


def handler(event, context):
    started = time.time()
    details = (event or {}).get("Details", {}) or {}
    data = details.get("ContactData", {}) or {}
    params = details.get("Parameters", {}) or {}
    attrs = data.get("Attributes", {}) or {}
    contact_id = data.get("ContactId", "unknown")
    instance_arn = data.get("InstanceARN", "")
    fields, summary = build_fields(params, attrs)
    try:
        resp = _client().create_case(
            domainId=os.environ["CASES_DOMAIN_ID"], templateId=os.environ["CASES_TEMPLATE_ID"],
            fields=fields, clientToken=f"{contact_id}-{summary['escalation_type']}"[:64],
        )
        case_id = resp["caseId"]
    except Exception as exc:  # noqa: BLE001 - the caller must still be transferred
        log("case_create_failed", contact_id=contact_id, error=str(exc), **summary)
        return {"case_status": "failed", "case_id": "", "case_error": type(exc).__name__}

    if instance_arn and contact_id != "unknown":
        try:
            _client().create_related_item(
                domainId=os.environ["CASES_DOMAIN_ID"], caseId=case_id, type="Contact",
                content={"contact": {"contactArn": f"{instance_arn}/contact/{contact_id}"}},
            )
        except Exception as exc:  # noqa: BLE001 - linking is best effort
            log("case_link_failed", contact_id=contact_id, case_id=case_id, error=str(exc))
    log("case_created", contact_id=contact_id, case_id=case_id,
        latency_ms=int((time.time() - started) * 1000), **summary)
    return {"case_status": "created", "case_id": case_id}
