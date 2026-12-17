"""Deterministic safety and normalisation rules used inside the agent container.

EMERGENCY_PATTERNS and normalize_plate MUST stay identical to the copies in
lambdas/lex_bridge/handler.py and lambdas/tools/handler.py.
tests/test_parity.py enforces this.
"""
import datetime as dt
import re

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

NUMBER_WORDS = {
    "zero": "0", "oh": "0", "one": "1", "two": "2", "three": "3", "four": "4",
    "five": "5", "six": "6", "seven": "7", "eight": "8", "nine": "9",
}


def is_emergency(text):
    return bool(text) and bool(EMERGENCY_RE.search(text))


WEEKDAYS = ('monday', 'tuesday', 'wednesday', 'thursday', 'friday', 'saturday', 'sunday')


def next_weekday_date(text, today):
    """Resolve a single explicit 'next weekday' in workshop local time."""
    days = re.findall(r'\b(' + '|'.join(WEEKDAYS) + r')\b', text.lower())
    if len(days) == 1 and re.search(r'\bnext\s+' + days[0] + r'\b', text.lower()):
        delta = (WEEKDAYS.index(days[0]) - today.weekday()) % 7 or 7
        return (today + dt.timedelta(days=delta)).isoformat()
    return None


def normalize_plate(raw):
    tokens = re.split(r"[\s\-\.,]+", str(raw or "").lower().strip())
    out = [NUMBER_WORDS.get(tok, tok) for tok in tokens if tok]
    return re.sub(r"[^A-Za-z0-9]", "", "".join(out)).upper()


_MD = re.compile(r"[*#_`>|]+")


def speakable(text, limit=850):
    """Strip markdown and list markers so Polly reads clean sentences."""
    text = _MD.sub("", text or "")
    text = re.sub(r"^\s*[-•]\s*", "", text, flags=re.MULTILINE)
    text = re.sub(r"https?://\S+", "", text)
    text = re.sub(r"\s+", " ", text).strip()
    if len(text) > limit:
        cut = text[:limit]
        text = cut[: cut.rfind(".") + 1] if "." in cut else cut
    return text
