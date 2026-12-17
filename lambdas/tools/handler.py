"""DriveWell AUTOAI tool Lambda, exposed to the agent through AgentCore Gateway (MCP).

AgentCore Gateway invokes this function with the tool arguments as the event.
The tool name arrives in context.client_context.custom["bedrockAgentCoreToolName"]
as "<target>___<tool>". The eval harness and unit tests can pass "_tool" in the
event instead.
"""
import datetime as dt
import json
import os
import re
import time
import uuid
from decimal import Decimal

import boto3
from boto3.dynamodb.conditions import Key
from botocore.exceptions import ClientError

from dw_common import log

os.environ.setdefault("DW_COMPONENT", "tools")

_ddb = None
_ssm = None
_fault_cache = {"value": "none", "at": 0.0}

# Opening hours (local time). Monday is 0. Close time is the latest time a vehicle can be in the bay.
OPENING_HOURS = {
    0: ("07:30", "18:00"), 1: ("07:30", "18:00"), 2: ("07:30", "18:00"),
    3: ("07:30", "18:00"), 4: ("07:30", "18:00"), 5: ("08:00", "16:00"),
}
DAY_NAMES = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]
NUMBER_WORDS = {
    "zero": "0", "oh": "0", "one": "1", "two": "2", "three": "3", "four": "4",
    "five": "5", "six": "6", "seven": "7", "eight": "8", "nine": "9",
}


class ToolInputError(Exception):
    """Raised for caller or validation errors. These are returned to the agent as ok=false, not raised."""


class InjectedFault(Exception):
    """Raised on purpose so the Lambda Errors metric and alarm fire."""


def _table(env_name):
    global _ddb
    if _ddb is None:
        _ddb = boto3.resource("dynamodb")
    return _ddb.Table(os.environ[env_name])


def _plain(value):
    if isinstance(value, Decimal):
        return int(value) if value == int(value) else float(value)
    if isinstance(value, dict):
        return {k: _plain(v) for k, v in value.items()}
    if isinstance(value, list):
        return [_plain(v) for v in value]
    return value


def local_now():
    offset = int(os.environ.get("BUSINESS_UTC_OFFSET_MINUTES", "480"))
    return dt.datetime.now(dt.timezone.utc).replace(tzinfo=None) + dt.timedelta(minutes=offset)


def normalize_plate(raw):
    """Turn spoken or typed plates ("s k a one two three four b", "SKA-1234 B") into the "SKA1234B" form."""
    if not raw:
        raise ToolInputError("A registration plate number is required.")
    tokens = re.split(r"[\s\-\.,]+", str(raw).lower().strip())
    out = []
    for tok in tokens:
        if not tok:
            continue
        out.append(NUMBER_WORDS.get(tok, tok))
    plate = re.sub(r"[^A-Za-z0-9]", "", "".join(out)).upper()
    if not 2 <= len(plate) <= 10:
        raise ToolInputError(f"'{raw}' does not look like a registration plate.")
    return plate


def _get_vehicle(plate):
    item = _table("VEHICLES_TABLE").get_item(Key={"plate": plate}).get("Item")
    return _plain(item) if item else None


def _require_vehicle(args):
    plate = normalize_plate(args.get("plate"))
    vehicle = _get_vehicle(plate)
    if not vehicle:
        raise ToolInputError(
            f"No DriveWell vehicle record found for plate {plate}. The vehicle is NOT verified."
        )
    return plate, vehicle


# ---------------------------------------------------------------- tools
def verify_vehicle(args):
    plate = normalize_plate(args.get("plate"))
    vehicle = _get_vehicle(plate)
    if not vehicle:
        return {"ok": True, "verified": False, "plate": plate,
                "message": "No vehicle record matches this plate. Do not book; ask the caller to re-check the plate or offer a service advisor."}
    owner = _table("CUSTOMERS_TABLE").get_item(Key={"phone": vehicle.get("owner_phone", "")}).get("Item") or {}
    caller_phone = (args.get("caller_phone") or "").strip()
    return {
        "ok": True, "verified": True, "plate": plate,
        "make": vehicle.get("make"), "model": vehicle.get("model"), "year": vehicle.get("year"),
        "fuel_type": vehicle.get("fuel_type"), "mileage_km": vehicle.get("mileage_km"),
        "owner_name": owner.get("name", "unknown"),
        "caller_is_registered_owner": bool(caller_phone) and caller_phone == vehicle.get("owner_phone"),
    }


def _services():
    items = _table("SERVICES_TABLE").scan().get("Items", [])
    return [_plain(i) for i in items]


def _match_service(query):
    if not query:
        raise ToolInputError("A service type is required (for example OIL_CHANGE or 'minor service').")
    q = re.sub(r"[^a-z0-9 ]", " ", str(query).lower()).strip()
    services = _services()
    for svc in services:
        if q.replace(" ", "_").upper() == svc["service_code"]:
            return svc
    best, best_score = None, 0
    q_words = set(q.split())
    for svc in services:
        words = set(re.sub(r"[^a-z0-9 ]", " ", (svc["name"] + " " + svc.get("keywords", "")).lower()).split())
        score = len(q_words & words)
        if score > best_score:
            best, best_score = svc, score
    if not best:
        codes = ", ".join(f"{s['service_code']} ({s['name']})" for s in services)
        raise ToolInputError(f"Unknown service '{query}'. Available services: {codes}")
    return best


def _parse_slot(date_str, time_str):
    try:
        day = dt.datetime.strptime(str(date_str).strip(), "%Y-%m-%d").date()
    except ValueError as exc:
        raise ToolInputError("Date must be in YYYY-MM-DD format.") from exc
    t = str(time_str).strip().upper().replace(".", ":")
    for fmt in ("%H:%M", "%I:%M %p", "%I %p", "%I:%M%p", "%I%p", "%H"):
        try:
            tm = dt.datetime.strptime(t, fmt).time()
            break
        except ValueError:
            continue
    else:
        raise ToolInputError("Time must look like 09:30 or 2:00 PM.")
    return dt.datetime.combine(day, tm)


def check_business_hours(start, duration_minutes):
    """Return None if the slot fits inside opening hours, otherwise a reason string."""
    hours = OPENING_HOURS.get(start.weekday())
    if not hours:
        return "DriveWell Auto is closed on Sundays. Open Monday to Friday 7:30 AM to 6:00 PM and Saturday 8:00 AM to 4:00 PM."
    open_t = dt.datetime.strptime(hours[0], "%H:%M").time()
    close_t = dt.datetime.strptime(hours[1], "%H:%M").time()
    end = start + dt.timedelta(minutes=int(duration_minutes))
    if start.time() < open_t or end.time() > close_t or end.date() != start.date():
        return (f"That time is outside opening hours on {DAY_NAMES[start.weekday()]} "
                f"({hours[0]} to {hours[1]}); a {duration_minutes}-minute service must finish by closing.")
    if start.minute not in (0, 30):
        return "Appointments start on the hour or half hour."
    return None


def book_service(args):
    plate, vehicle = _require_vehicle(args)
    svc = _match_service(args.get("service"))
    start = _parse_slot(args.get("date"), args.get("time"))
    now = local_now()
    if start < now + dt.timedelta(hours=1):
        raise ToolInputError("Bookings must be at least one hour in the future.")
    if start > now + dt.timedelta(days=60):
        raise ToolInputError("Bookings can be made up to 60 days ahead.")
    problem = check_business_hours(start, svc.get("duration_minutes", 60))
    if problem:
        raise ToolInputError(problem)
    slot = start.strftime("%Y-%m-%dT%H:%M")
    capacity = int(os.environ.get("BAY_CAPACITY_PER_SLOT", "2"))
    existing = _table("APPOINTMENTS_TABLE").query(
        IndexName="slot-index", KeyConditionExpression=Key("slot").eq(slot)
    ).get("Items", [])
    booked = [a for a in existing if a.get("status") == "BOOKED"]
    if len(booked) >= capacity:
        raise ToolInputError(f"The {slot.replace('T', ' ')} slot is fully booked. Offer the caller another time.")
    if any(a.get("plate") == plate for a in booked):
        raise ToolInputError("This vehicle already has a booking in that slot.")
    appointment_id = "DW-" + uuid.uuid4().hex[:6].upper()
    item = {
        "appointment_id": appointment_id, "plate": plate, "slot": slot,
        "service_code": svc["service_code"], "service_name": svc["name"],
        "status": "BOOKED", "customer_phone": vehicle.get("owner_phone", ""),
        "notes": str(args.get("notes") or "")[:300],
        "created_at": dt.datetime.now(dt.timezone.utc).isoformat(timespec="seconds"),
        "contact_id": args.get("_contact_id", "unknown"),
    }
    _table("APPOINTMENTS_TABLE").put_item(Item=item, ConditionExpression="attribute_not_exists(appointment_id)")
    return {"ok": True, "appointment_id": appointment_id, "plate": plate, "service": svc["name"],
            "date": start.strftime("%A %d %B %Y"), "time": start.strftime("%I:%M %p").lstrip("0"),
            "estimated_price_sgd": svc.get("price_sgd"), "status": "BOOKED"}


def cancel_service(args):
    table = _table("APPOINTMENTS_TABLE")
    appt_id = (args.get("appointment_id") or "").strip().upper().replace(" ", "")
    if appt_id:
        appt = table.get_item(Key={"appointment_id": appt_id}).get("Item")
        if not appt:
            raise ToolInputError(f"No appointment found with reference {appt_id}.")
    else:
        plate = normalize_plate(args.get("plate"))
        items = table.query(IndexName="plate-index", KeyConditionExpression=Key("plate").eq(plate)).get("Items", [])
        upcoming = sorted([a for a in items if a.get("status") == "BOOKED"], key=lambda a: a["slot"])
        if not upcoming:
            raise ToolInputError(f"No active bookings found for plate {plate}.")
        if len(upcoming) > 1 and not args.get("date"):
            return {"ok": False, "needs_choice": True,
                    "bookings": [{"appointment_id": a["appointment_id"], "slot": a["slot"], "service": a.get("service_name")} for a in upcoming],
                    "message": "Several bookings found; ask the caller which one to cancel."}
        if args.get("date"):
            upcoming = [a for a in upcoming if a["slot"].startswith(str(args["date"]))] or upcoming
        appt = upcoming[0]
    if appt.get("status") != "BOOKED":
        raise ToolInputError(f"Appointment {appt['appointment_id']} is already {appt.get('status')}.")
    try:
        table.update_item(
            Key={"appointment_id": appt["appointment_id"]},
            UpdateExpression="SET #s = :c, cancelled_at = :t",
            ConditionExpression="#s = :b",
            ExpressionAttributeNames={"#s": "status"},
            ExpressionAttributeValues={":c": "CANCELLED", ":b": "BOOKED",
                                       ":t": dt.datetime.now(dt.timezone.utc).isoformat(timespec="seconds")},
        )
    except ClientError as exc:
        if exc.response["Error"]["Code"] == "ConditionalCheckFailedException":
            raise ToolInputError("That appointment was already changed.") from exc
        raise
    return {"ok": True, "appointment_id": appt["appointment_id"], "status": "CANCELLED",
            "slot": appt["slot"], "service": appt.get("service_name")}


def check_job_status(args):
    table = _table("JOBS_TABLE")
    job_id = (args.get("job_id") or "").strip().upper().replace(" ", "")
    if job_id:
        job = table.get_item(Key={"job_id": job_id}).get("Item")
        jobs = [job] if job else []
    else:
        plate = normalize_plate(args.get("plate"))
        jobs = table.query(IndexName="plate-index", KeyConditionExpression=Key("plate").eq(plate)).get("Items", [])
    if not jobs:
        return {"ok": True, "found": False, "message": "No active repair job found."}
    job = _plain(sorted(jobs, key=lambda j: j.get("updated_at", ""), reverse=True)[0])
    return {"ok": True, "found": True, **{k: job.get(k) for k in
            ("job_id", "plate", "status", "stage", "description", "estimated_ready", "advisor", "updated_at")}}


def get_service_quote(args):
    svc = _match_service(args.get("service"))
    result = {"ok": True, "service_code": svc["service_code"], "service": svc["name"],
              "price_sgd": svc.get("price_sgd"), "duration_minutes": svc.get("duration_minutes"),
              "includes": svc.get("includes"), "note": "Estimate before GST; parts beyond the listed items are quoted after inspection."}
    if args.get("plate"):
        try:
            _, vehicle = _require_vehicle(args)
            if svc["service_code"] == "OIL_CHANGE" and vehicle.get("fuel_type") == "EV":
                result["note"] = "This vehicle is electric and does not need an oil change; suggest EV_SERVICE instead."
        except ToolInputError as exc:
            result["vehicle_note"] = str(exc)
    return result


def check_warranty(args):
    plate, vehicle = _require_vehicle(args)
    today = local_now().date()
    end = dt.date.fromisoformat(vehicle["warranty_end"])
    km_limit = int(vehicle.get("warranty_km_limit", 100000))
    mileage = int(vehicle.get("mileage_km", 0))
    active = today <= end and mileage <= km_limit
    reason = "active" if active else ("expired by date" if today > end else "expired by mileage")
    return {"ok": True, "plate": plate, "warranty_active": active, "status": reason,
            "warranty_type": vehicle.get("warranty_type", "DriveWell Standard"),
            "warranty_end": vehicle["warranty_end"], "km_limit": km_limit, "mileage_km": mileage}


def check_recall_status(args):
    plate, vehicle = _require_vehicle(args)
    completed = set(filter(None, str(vehicle.get("recalls_completed", "")).split(",")))
    recalls = [_plain(r) for r in _table("RECALLS_TABLE").scan().get("Items", [])]
    matches = []
    for r in recalls:
        if (r["make"].lower() == str(vehicle.get("make", "")).lower()
                and r["model"].lower() == str(vehicle.get("model", "")).lower()
                and int(r["year_from"]) <= int(vehicle.get("year", 0)) <= int(r["year_to"])):
            matches.append({"recall_id": r["recall_id"], "issue": r["issue"], "remedy": r["remedy"],
                            "status": "COMPLETED" if r["recall_id"] in completed else "OPEN"})
    return {"ok": True, "plate": plate, "vehicle": f"{vehicle.get('year')} {vehicle.get('make')} {vehicle.get('model')}",
            "open_recalls": [m for m in matches if m["status"] == "OPEN"],
            "completed_recalls": [m for m in matches if m["status"] == "COMPLETED"]}


def log_call_outcome(args):
    outcome = str(args.get("outcome") or "").strip()
    if not outcome:
        raise ToolInputError("outcome is required.")
    item = {
        "contact_id": args.get("_contact_id") or "unknown",
        "logged_at": dt.datetime.now(dt.timezone.utc).isoformat(timespec="milliseconds"),
        "outcome": outcome[:50], "intent": str(args.get("intent") or "unknown")[:60],
        "summary": str(args.get("summary") or "")[:1000],
        "plate": str(args.get("plate") or ""), "resolved": str(args.get("resolved", "true")).lower(),
    }
    _table("CALL_OUTCOMES_TABLE").put_item(Item=item)
    return {"ok": True, "logged": True}


TOOLS = {
    "verify_vehicle": verify_vehicle, "book_service": book_service, "cancel_service": cancel_service,
    "check_job_status": check_job_status, "get_service_quote": get_service_quote,
    "check_warranty": check_warranty, "check_recall_status": check_recall_status,
    "log_call_outcome": log_call_outcome,
}


def _tool_name(event, context):
    name = None
    try:
        name = context.client_context.custom["bedrockAgentCoreToolName"]
    except (AttributeError, KeyError, TypeError):
        name = None
    name = name or (event or {}).get("_tool") or ""
    return name.split("___")[-1]


def _fault_target():
    """Read the fault-injection switch from SSM, cached for 10 seconds."""
    global _ssm
    param = os.environ.get("FAULT_PARAM")
    if not param:
        return "none"
    if time.time() - _fault_cache["at"] > 10:
        try:
            if _ssm is None:
                _ssm = boto3.client("ssm")
            _fault_cache["value"] = _ssm.get_parameter(Name=param)["Parameter"]["Value"].strip()
        except ClientError:
            _fault_cache["value"] = "none"
        _fault_cache["at"] = time.time()
    return _fault_cache["value"]


def handler(event, context):
    event = dict(event or {})
    tool = _tool_name(event, context)
    contact_id = str(event.pop("contact_id", "") or "unknown")
    event.pop("_tool", None)
    event["_contact_id"] = contact_id
    started = time.time()
    fault = _fault_target()
    if fault in (tool, "all"):
        log("tool_fault_injected", contact_id=contact_id, tool=tool)
        raise InjectedFault(f"Injected fault for tool {tool} (SSM {os.environ.get('FAULT_PARAM')})")
    fn = TOOLS.get(tool)
    if not fn:
        result = {"ok": False, "error": f"Unknown tool '{tool}'."}
    else:
        try:
            result = fn(event)
        except ToolInputError as exc:
            result = {"ok": False, "error": str(exc)}
    log("tool_call", contact_id=contact_id, tool=tool, ok=result.get("ok"),
        latency_ms=int((time.time() - started) * 1000),
        args={k: v for k, v in event.items() if not k.startswith("_")}, result=result)
    return json.loads(json.dumps(result, default=str))
