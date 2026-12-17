"""Rules that exist in more than one deployable must stay identical."""
import pytest

import rules
from conftest import load_module


@pytest.fixture(scope="module")
def mods():
    return load_module("bridge_p", "lambdas/lex_bridge/handler.py"), load_module("tools_p", "lambdas/tools/handler.py")


def test_emergency_patterns_identical(mods):
    bridge, _ = mods
    assert bridge.EMERGENCY_PATTERNS == rules.EMERGENCY_PATTERNS


@pytest.mark.parametrize("raw", ["s k a one two three four b", "SGX-4821 K", "slb 7733 c", "oh one two", "S.M.B. 5150 E"])
def test_plate_normalisation_identical(mods, raw):
    _, tools = mods
    assert tools.normalize_plate(raw) == rules.normalize_plate(raw)


def test_number_words_identical(mods):
    _, tools = mods
    assert tools.NUMBER_WORDS == rules.NUMBER_WORDS


def test_speakable_strips_markdown():
    assert rules.speakable("**Hello** - see https://x.y\n- item") == "Hello - see item"
