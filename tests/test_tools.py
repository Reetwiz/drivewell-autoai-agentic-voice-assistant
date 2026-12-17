import datetime as dt
from types import SimpleNamespace

import pytest

from conftest import load_module


@pytest.fixture
def tools(ddb_tables, monkeypatch):
    monkeypatch.setenv("BUSINESS_UTC_OFFSET_MINUTES", "480")
    monkeypatch.setenv("BAY_CAPACITY_PER_SLOT", "2")
    monkeypatch.delenv("FAULT_PARAM", raising=False)
    mod = load_module("tools_handler", "lambdas/tools/handler.py")
    monkeypatch.setattr(mod, "local_now", lambda: dt.datetime(2026, 12, 1, 8))
    mod._ddb = None
    return mod


def call(tools, name, **args):
    return tools.handler({"_tool": name, "contact_id": "test-contact", **args}, None)


def next_weekday(tools, weekday, min_days=2):
    d = tools.local_now().date() + dt.timedelta(days=min_days)
    while d.weekday() != weekday:
        d += dt.timedelta(days=1)
    return d.isoformat()


@pytest.mark.parametrize("raw", ["s k a one two three four b", "SKA-1234 B", "ska1234b", "S.K.A 1234 B"])
def test_normalize_plate_spoken_and_typed(tools, raw):
    assert tools.normalize_plate(raw) == "SKA1234B"


def test_verify_known_vehicle_and_owner(tools):
    r = call(tools, "verify_vehicle", plate="SKA 1234 B", caller_phone="+6591234567")
    assert r["verified"] is True and r["caller_is_registered_owner"] is True and r["make"] == "Toyota"


def test_verify_unknown_vehicle_is_not_verified(tools):
    r = call(tools, "verify_vehicle", plate="SZZ9999Z")
    assert r["ok"] is True and r["verified"] is False


def test_book_service_writes_appointment(tools, ddb_tables):
    day = next_weekday(tools, 1)  # Tuesday
    r = call(tools, "book_service", plate="SKA1234B", service="oil change", date=day, time="10:00 AM")
    assert r["ok"] is True and r["appointment_id"].startswith("DW-") and r["estimated_price_sgd"] == 89
    item = ddb_tables.Table("t-appointments").get_item(Key={"appointment_id": r["appointment_id"]})["Item"]
    assert item["slot"] == f"{day}T10:00" and item["status"] == "BOOKED" and item["contact_id"] == "test-contact"


def test_book_on_sunday_is_rejected(tools):
    r = call(tools, "book_service", plate="SKA1234B", service="OIL_CHANGE", date=next_weekday(tools, 6), time="11:00")
    assert r["ok"] is False and "closed on Sundays" in r["error"]


def test_book_must_finish_before_closing(tools):
    # MAJOR_SERVICE is longer than 30 minutes, so a 17:30 start on a weekday cannot finish by 18:00
    r = call(tools, "book_service", plate="SKA1234B", service="MAJOR_SERVICE", date=next_weekday(tools, 2), time="5:30 PM")
    assert r["ok"] is False and "outside opening hours" in r["error"]


def test_book_rejects_quarter_hour_start(tools):
    r = call(tools, "book_service", plate="SKA1234B", service="OIL_CHANGE", date=next_weekday(tools, 3), time="10:15")
    assert r["ok"] is False and "half hour" in r["error"]


def test_bay_capacity_per_slot(tools):
    day = next_weekday(tools, 4)
    assert call(tools, "book_service", plate="SKA1234B", service="OIL_CHANGE", date=day, time="09:00")["ok"]
    assert call(tools, "book_service", plate="SLB7733C", service="EV_SERVICE", date=day, time="09:00")["ok"]
    r = call(tools, "book_service", plate="SMB5150E", service="OIL_CHANGE", date=day, time="09:00")
    assert r["ok"] is False and "fully booked" in r["error"]


def test_cancel_seeded_booking_then_again(tools, ddb_tables):
    r = call(tools, "cancel_service", appointment_id="dw-a1001")
    assert r["ok"] is True and r["status"] == "CANCELLED"
    assert ddb_tables.Table("t-appointments").get_item(Key={"appointment_id": "DW-A1001"})["Item"]["status"] == "CANCELLED"
    again = call(tools, "cancel_service", appointment_id="DW-A1001")
    assert again["ok"] is False and "already CANCELLED" in again["error"]


def test_job_status_by_plate(tools):
    r = call(tools, "check_job_status", plate="SKA1234B")
    assert r["found"] is True and r["status"] == "IN_PROGRESS" and "parts" in r["stage"].lower()


def test_quote_matches_seed_price(tools):
    r = call(tools, "get_service_quote", service="brake pad replacement")
    assert r["service_code"] == "BRAKE_PADS" and r["price_sgd"] == 220


def test_quote_oil_change_for_ev_suggests_ev_service(tools):
    r = call(tools, "get_service_quote", service="OIL_CHANGE", plate="SLB7733C")
    assert "EV_SERVICE" in r["note"]


def test_warranty_active_and_expired(tools):
    assert call(tools, "check_warranty", plate="SKA1234B")["warranty_active"] is True
    expired = call(tools, "check_warranty", plate="SGX4821K")
    assert expired["warranty_active"] is False and expired["status"].startswith("expired")


@pytest.mark.parametrize("plate,open_count,done_count", [
    ("SKA1234B", 1, 0),  # Corolla 2022 within 2020-2022 recall range
    ("SLB7733C", 0, 1),  # Ioniq 5 recall already completed
    ("SMB5150E", 0, 0),  # CX-5 2020 outside the 2017-2018 range
    ("SGX4821K", 0, 0),
])
def test_recalls_match_make_model_year(tools, plate, open_count, done_count):
    r = call(tools, "check_recall_status", plate=plate)
    assert (len(r["open_recalls"]), len(r["completed_recalls"])) == (open_count, done_count)


def test_log_call_outcome(tools, ddb_tables):
    assert call(tools, "log_call_outcome", outcome="resolved", intent="book_service", summary="Booked")["ok"]
    items = ddb_tables.Table("t-outcomes").scan()["Items"]
    assert items[0]["contact_id"] == "test-contact" and items[0]["outcome"] == "resolved"


def test_unknown_tool(tools):
    assert call(tools, "make_coffee")["ok"] is False


def test_tool_name_from_gateway_context(tools):
    ctx = SimpleNamespace(client_context=SimpleNamespace(custom={"bedrockAgentCoreToolName": "tools___get_service_quote"}))
    r = tools.handler({"service": "wheel alignment", "contact_id": "c1"}, ctx)
    assert r["service_code"] == "WHEEL_ALIGNMENT"


def test_fault_injection_raises(tools, monkeypatch):
    import boto3
    boto3.client("ssm", region_name="ap-southeast-1").put_parameter(Name="/t/fault", Value="book_service", Type="String")
    monkeypatch.setenv("FAULT_PARAM", "/t/fault")
    tools._ssm = None
    tools._fault_cache.update(value="none", at=0.0)
    with pytest.raises(tools.InjectedFault):
        call(tools, "book_service", plate="SKA1234B", service="OIL_CHANGE", date="2030-01-01", time="10:00")
    assert call(tools, "get_service_quote", service="OIL_CHANGE")["ok"] is True
