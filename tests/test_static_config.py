"""Static checks on Terraform-declared content that the AWS APIs validate only at apply time."""
import json
import os
import re

import pytest

from conftest import ROOT, SEED

LEX_TF = open(os.path.join(ROOT, "terraform", "modules", "contact-center", "lex.tf")).read()
GUARDRAIL_TF = open(os.path.join(ROOT, "terraform", "modules", "guardrails", "main.tf")).read()


def lex_intents():
    block = LEX_TF[LEX_TF.index("lex_intents = {"):]
    found = re.findall(r"(\w+) = \{\s*description\s*=\s*\"([^\"]*)\"\s*utterances\s*=\s*\[(.*?)\]", block, re.S)
    return {name: (desc, re.findall(r"\"([^\"]*)\"", utt)) for name, desc, utt in found}


def test_lex_intents_parsed():
    intents = lex_intents()
    assert {"BookService", "CancelService", "CheckJobStatus", "GetServiceQuote", "CheckWarranty", "CheckRecall",
            "PolicyQuestion", "SpeakToAgent", "EmergencyEscalation"} <= set(intents)


def test_lex_utterances_unique_and_valid():
    seen = {}
    for name, (desc, utts) in lex_intents().items():
        assert len(desc) <= 200 and utts, name
        for u in utts:
            assert re.fullmatch(r"[A-Za-z' ]{1,200}", u), f"{name}: '{u}' has characters Lex may reject"
            key = u.lower().strip()
            assert key not in seen, f"'{u}' in both {seen.get(key)} and {name}"
            seen[key] = name


def test_guardrail_topic_limits():
    topics = re.findall(r"name\s*=\s*\"([^\"]+)\"\s*\n\s*type\s*=\s*\"DENY\"\s*\n\s*definition\s*=\s*\"([^\"]+)\"\s*\n\s*examples\s*=\s*\[(.*?)\]", GUARDRAIL_TF, re.S)
    assert len(topics) == 3
    for name, definition, examples in topics:
        assert re.fullmatch(r"[0-9a-zA-Z\-_ !?.]{1,100}", name)
        assert len(definition) <= 200, f"{name} definition is {len(definition)} chars"
        ex = re.findall(r"\"([^\"]+)\"", examples)
        assert 1 <= len(ex) <= 5 and all(len(e) <= 100 for e in ex), name


def test_kb_prices_match_tool_prices():
    """RAG answers and the get_service_quote tool must never disagree on price."""
    kb = open(os.path.join(ROOT, "embedding", "kb", "service_menu_and_pricing.md")).read()
    for svc in SEED["services"]:
        m = re.search(rf"\({svc['service_code']}\):\s*([^,]+),", kb)
        assert m, f"{svc['service_code']} missing from the pricing document"
        text = m.group(1)
        if svc["price_sgd"] == 0:
            assert "free" in text.lower()
        else:
            assert f"{svc['price_sgd']} dollars" in text, f"{svc['service_code']}: KB says '{text}', seed says {svc['price_sgd']}"


def test_kb_documents_small_enough_for_chunking():
    kb_dir = os.path.join(ROOT, "embedding", "kb")
    docs = [f for f in os.listdir(kb_dir) if f.endswith(".md")]
    assert len(docs) >= 5
    for f in docs:
        text = open(os.path.join(kb_dir, f)).read()
        assert text.startswith("# ") and "## " in text, f"{f} needs a title and sections"


def test_seed_references_are_consistent():
    phones = {c["phone"] for c in SEED["customers"]}
    plates = {v["plate"] for v in SEED["vehicles"]}
    codes = {s["service_code"] for s in SEED["services"]}
    assert all(v["owner_phone"] in phones for v in SEED["vehicles"])
    assert all(j["plate"] in plates for j in SEED["jobs"])
    assert all(a["plate"] in plates and a["service_code"] in codes for a in SEED["appointments"])


@pytest.mark.parametrize("scenario_file", ["eval/scenarios.json"])
def test_eval_has_at_least_15_scenarios(scenario_file):
    sc = json.load(open(os.path.join(ROOT, scenario_file)))["scenarios"]
    assert len(sc) >= 15 and len({s["id"] for s in sc}) == len(sc)
    cats = " ".join(s["category"].lower() for s in sc)
    for needed in ("emergency", "denied topic", "rag", "tool failure", "booking", "injection"):
        assert needed in cats, needed
