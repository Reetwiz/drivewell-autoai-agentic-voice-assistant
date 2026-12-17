"""Static checks on the Amazon Connect flow template.
Rules mirror the Connect flow-language validator, so an invalid flow fails here, not at apply time."""
import json
import os
import re

import pytest

from conftest import ROOT

TEMPLATE = os.path.join(ROOT, "terraform", "modules", "contact-center", "templates", "contact_flow.json.tftpl")
REQUIRED_ERRORS = {
    "Compare": {"NoMatchingCondition"},
    "ConnectParticipantWithLexBot": {"NoMatchingError", "NoMatchingCondition"},
    "InvokeLambdaFunction": {"NoMatchingError"},
    "UpdateContactAttributes": {"NoMatchingError"},
    "UpdateContactTargetQueue": {"NoMatchingError"},
    "CheckHoursOfOperation": {"NoMatchingError"},
    "TransferContactToQueue": {"QueueAtCapacity", "NoMatchingError"},
}
FORBIDDEN_ERRORS = {"CheckHoursOfOperation": {"NoMatchingCondition"}, "Compare": {"NoMatchingError"}}


@pytest.fixture(scope="module")
def flow():
    raw = open(TEMPLATE).read()
    assert "%{" not in raw, "template directives are not expected in the flow"
    names = set(re.findall(r"\$\{(\w+)\}", raw))
    assert names == {"voice", "business_hours_arn", "session_init_arn", "create_case_arn", "lex_alias_arn",
                     "general_queue_arn", "emergency_queue_arn"}, names
    rendered = re.sub(r"\$\{(\w+)\}", lambda m: "Joanna" if m.group(1) == "voice" else f"arn:aws:test:::{m.group(1)}", raw)
    return json.loads(rendered)


def next_actions(action):
    t = action.get("Transitions", {})
    out = [t["NextAction"]] if t.get("NextAction") else []
    out += [c["NextAction"] for c in t.get("Conditions", [])]
    out += [e["NextAction"] for e in t.get("Errors", [])]
    return out


def test_ids_unique_and_targets_exist(flow):
    ids = [a["Identifier"] for a in flow["Actions"]]
    assert len(ids) == len(set(ids))
    assert flow["StartAction"] in ids
    for a in flow["Actions"]:
        for n in next_actions(a):
            assert n in ids, f"{a['Identifier']} -> missing {n}"


def test_every_action_reachable(flow):
    by_id = {a["Identifier"]: a for a in flow["Actions"]}
    seen, todo = set(), [flow["StartAction"]]
    while todo:
        cur = todo.pop()
        if cur in seen:
            continue
        seen.add(cur)
        todo += next_actions(by_id[cur])
    assert seen == set(by_id), f"unreachable: {set(by_id) - seen}"


def test_required_and_forbidden_error_branches(flow):
    for a in flow["Actions"]:
        errs = {e["ErrorType"] for e in a.get("Transitions", {}).get("Errors", [])}
        missing = REQUIRED_ERRORS.get(a["Type"], set()) - errs
        assert not missing, f"{a['Identifier']} ({a['Type']}) lacks {missing}"
        bad = FORBIDDEN_ERRORS.get(a["Type"], set()) & errs
        assert not bad, f"{a['Identifier']} ({a['Type']}) must not have {bad}"


def test_every_path_ends(flow):
    for a in flow["Actions"]:
        if a["Type"] != "DisconnectParticipant" and not a["Type"].startswith("TransferContactToQueue"):
            assert next_actions(a), f"{a['Identifier']} is a dead end"


def test_check_hours_has_true_and_false(flow):
    for a in [x for x in flow["Actions"] if x["Type"] == "CheckHoursOfOperation"]:
        vals = {c["Condition"]["Operands"][0] for c in a["Transitions"]["Conditions"]}
        assert vals == {"True", "False"}


def test_message_has_single_text_or_ssml(flow):
    for a in [x for x in flow["Actions"] if x["Type"] == "MessageParticipant"]:
        assert len({"Text", "SSML"} & set(a["Parameters"])) == 1


def test_transfer_has_no_queue_param(flow):
    for a in [x for x in flow["Actions"] if x["Type"] == "TransferContactToQueue"]:
        assert a.get("Parameters", {}) == {}


def test_tool_routing_matches_bridge_values(flow):
    compare = next(a for a in flow["Actions"] if a["Identifier"] == "route-on-tool")
    assert compare["Parameters"]["ComparisonValue"] == "$.Lex.SessionAttributes.Tool"
    values = {c["Condition"]["Operands"][0] for c in compare["Transitions"]["Conditions"]}
    assert values == {"EscalateEmergency", "Escalate", "Complete"}


def test_lambdas_validate_string_map(flow):
    for a in [x for x in flow["Actions"] if x["Type"] == "InvokeLambdaFunction"]:
        assert a["Parameters"]["ResponseValidation"]["ResponseType"] == "STRING_MAP"
        assert int(a["Parameters"]["InvocationTimeLimitSeconds"]) <= 8


def test_emergency_path_always_reaches_a_human_or_safety_message(flow):
    by_id = {a["Identifier"]: a for a in flow["Actions"]}
    case = by_id["case-emergency"]
    assert {e["NextAction"] for e in case["Transitions"]["Errors"]} <= {"set-emergency-queue", "save-case-emg"}
    fallback = by_id["msg-emergency-fallback"]["Parameters"]["Text"]
    assert "995" in fallback and "999" in fallback
