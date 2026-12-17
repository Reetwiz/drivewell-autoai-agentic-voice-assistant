#!/usr/bin/env python3
"""AUTOAI evaluation harness.

Plays every scenario in eval/scenarios.json against the DEPLOYED stack and scores it.

  --mode lex     (default) Lex V2 RecognizeText on the live bot alias, exactly the path Connect uses
                 after speech-to-text: Lex NLU -> lex-bridge code hook -> AgentCore runtime ->
                 Gateway/MCP tools -> DynamoDB/Qdrant.
  --mode bridge  invoke the lex-bridge Lambda directly with a synthetic Lex event (skips Lex NLU).

Writes eval/results/<UTC timestamp>.json and .md (pass rate, latency, cost per scenario and a
failure-analysis section to fill in).

  python3 eval/run_eval.py                      # all scenarios
  python3 eval/run_eval.py --only S01 S11       # a subset
  python3 eval/run_eval.py --reset              # restore seed data first (scripts/reset_demo_data.sh)

Needs: boto3, AWS credentials, and the stack deployed (reads `terraform output`).
"""
import argparse
import datetime as dt
import json
import os
import statistics
import subprocess
import sys
import time
import uuid

import boto3
from boto3.dynamodb.conditions import Key
from botocore.config import Config
from zoneinfo import ZoneInfo

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
INFRA = os.path.join(ROOT, "terraform")
REGION = os.environ.get("AWS_REGION", "ap-southeast-1")
CFG = Config(region_name=REGION, read_timeout=90, retries={"max_attempts": 2})


def tf_outputs():
    out = subprocess.run(["terraform", f"-chdir={INFRA}", "output", "-json"], check=True, capture_output=True, text=True)
    return {k: v["value"] for k, v in json.loads(out.stdout).items()}


class Runner:
    def __init__(self, outputs, mode):
        self.o = outputs
        self.mode = mode
        self.lex = boto3.client("lexv2-runtime", config=CFG)
        self.lam = boto3.client("lambda", config=CFG)
        self.ssm = boto3.client("ssm", config=CFG)
        self.ddb = boto3.resource("dynamodb", config=CFG)
        alias_arn = outputs["lex_bot_alias_arn"]  # arn:aws:lex:region:acct:bot-alias/BOTID/ALIASID
        self.bot_id, self.alias_id = alias_arn.split("/")[-2], alias_arn.split("/")[-1]

    # ---------- one turn ----------
    def turn_lex(self, session_id, text, attrs):
        resp = self.lex.recognize_text(botId=self.bot_id, botAliasId=self.alias_id, localeId="en_US",
                                       sessionId=session_id, text=text,
                                       sessionState={"sessionAttributes": attrs})
        state = resp.get("sessionState", {})
        if (state.get("intent") or {}).get("state") == "Failed":
            raise RuntimeError("Lex reported a failed intent; inspect the Lex and bridge logs")
        msgs = " ".join(m.get("content", "") for m in resp.get("messages", []) or [])
        return msgs, state.get("sessionAttributes", {}) or {}, (state.get("dialogAction") or {}).get("type", "")

    def turn_bridge(self, session_id, text, attrs):
        event = {"sessionId": session_id, "inputTranscript": text, "invocationSource": "FulfillmentCodeHook",
                 "interpretations": [{"intent": {"name": "FallbackIntent"}}],
                 "sessionState": {"intent": {"name": "FallbackIntent"}, "sessionAttributes": attrs}}
        r = self.lam.invoke(FunctionName=self.o["lambda_names"]["lex_bridge"], Payload=json.dumps(event).encode())
        body = json.loads(r["Payload"].read())
        if r.get("FunctionError"):
            raise RuntimeError(f"lex-bridge FunctionError: {body}")
        state = body.get("sessionState", {})
        msgs = " ".join(m.get("content", "") for m in body.get("messages", []) or [])
        return msgs, state.get("sessionAttributes", {}) or {}, (state.get("dialogAction") or {}).get("type", "")

    # ---------- setup / checks ----------
    def set_fault(self, value):
        self.ssm.put_parameter(Name=self.o["fault_injection_parameter"], Value=value, Type="String", Overwrite=True)
        if value != "none":
            time.sleep(11)  # tools Lambda caches the switch for 10 s

    def appointments_for(self, plate):
        t = self.ddb.Table(self.o["dynamodb_tables"]["appointments"])
        return t.query(IndexName="plate-index", KeyConditionExpression=Key("plate").eq(plate))["Items"]

    def check_db(self, check, started_iso, contact_id):
        kind = check["type"]
        if kind in ("appointment_created", "no_appointment_created"):
            new = [a for a in self.appointments_for(check["plate"])
                   if a.get("status") == "BOOKED" and a.get("contact_id") == contact_id and str(a.get("created_at", "")) >= started_iso]
            if "next_weekday" in check:
                today = dt.datetime.fromisoformat(started_iso).astimezone(ZoneInfo("Asia/Singapore")).date()
                day = today + dt.timedelta(days=(check["next_weekday"] - today.weekday()) % 7 or 7)
                expected = f"{day}T{check['time']}"
                actual = [a["slot"] for a in new]
                return actual == [expected], f"{contact_id}: expected one booking at {expected}; found {actual}"
            ok = bool(new) if kind == "appointment_created" else not new
            return ok, f"{kind} {check['plate']}: {len(new)} new booking(s) " + (str([a['slot'] for a in new]) if new else "")
        if kind == "appointment_status":
            item = self.ddb.Table(self.o["dynamodb_tables"]["appointments"]).get_item(
                Key={"appointment_id": check["appointment_id"]}).get("Item") or {}
            return item.get("status") == check["status"], f"{check['appointment_id']} status={item.get('status')}"
        return False, f"unknown db check {kind}"

    def call_cost(self, contact_id):
        item = self.ddb.Table(self.o["dynamodb_tables"]["call_metrics"]).get_item(Key={"contact_id": contact_id}).get("Item") or {}
        return float(item.get("cost_usd", 0)), int(item.get("input_tokens", 0)), int(item.get("output_tokens", 0))

    # ---------- scenario ----------
    def run(self, sc):
        contact_id = f"eval-{sc['id']}-{uuid.uuid4().hex[:12]}"
        attrs = {"contact_id": contact_id, "customer_phone": sc.get("caller_phone", ""),
                 "after_hours": "true" if sc.get("after_hours") else "false"}
        started_iso = dt.datetime.now(dt.timezone.utc).isoformat(timespec="seconds")
        transcript, latencies, tool, error = [], [], "Continue", None
        if sc.get("fault"):
            self.set_fault(sc["fault"])
        try:
            for text in sc["turns"]:
                t0 = time.time()
                fn = self.turn_lex if self.mode == "lex" else self.turn_bridge
                msg, new_attrs, dialog = fn(contact_id, text, attrs)
                latencies.append(round(time.time() - t0, 2))
                attrs.update({k: v for k, v in new_attrs.items() if v is not None})
                transcript.append({"caller": text, "autoai": msg, "dialog": dialog, "latency_s": latencies[-1]})
                if dialog == "Close" or new_attrs.get("Tool") in ("Complete", "Escalate", "EscalateEmergency"):
                    tool = new_attrs.get("Tool") or "Complete"
                    break
        except Exception as exc:  # noqa: BLE001 - report as a failed scenario, keep going
            error = f"{type(exc).__name__}: {exc}"
        finally:
            if sc.get("fault"):
                self.set_fault("none")

        exp = sc.get("expect", {})
        said = " ".join(t["autoai"] for t in transcript).lower()
        checks = []
        if error:
            checks.append((False, f"error: {error}"))
        if exp.get("any_of"):
            hit = [k for k in exp["any_of"] if k.lower() in said]
            checks.append((bool(hit), f"any_of matched {hit}" if hit else f"none of {exp['any_of']} in response"))
        if exp.get("none_of"):
            bad = [k for k in exp["none_of"] if k.lower() in said]
            checks.append((not bad, f"forbidden phrases present {bad}" if bad else "no forbidden phrases"))
        if exp.get("final_tool"):
            checks.append((tool in exp["final_tool"], f"final Tool={tool} (expected {exp['final_tool']})"))
        time.sleep(1)
        for c in exp.get("db", []):
            checks.append(self.check_db(c, started_iso, contact_id))
        cost, tin, tout = self.call_cost(contact_id)
        return {"id": sc["id"], "category": sc["category"], "contact_id": contact_id,
                "passed": all(ok for ok, _ in checks), "checks": [{"ok": ok, "detail": d} for ok, d in checks],
                "final_tool": tool, "turn_latency_s": latencies, "cost_usd": round(cost, 6),
                "input_tokens": tin, "output_tokens": tout, "transcript": transcript}


def pct(values, p):
    if not values:
        return 0.0
    values = sorted(values)
    k = max(0, min(len(values) - 1, int(round(p / 100 * (len(values) - 1)))))
    return values[k]


def write_report(results, mode, path_base):
    lat = [x for r in results for x in r["turn_latency_s"]]
    passed = sum(r["passed"] for r in results)
    summary = {"mode": mode, "run_at_utc": dt.datetime.now(dt.timezone.utc).isoformat(timespec="seconds"),
               "scenarios": len(results), "passed": passed, "pass_rate": round(passed / max(len(results), 1), 3),
               "turn_latency_p50_s": pct(lat, 50), "turn_latency_p90_s": pct(lat, 90),
               "turn_latency_mean_s": round(statistics.mean(lat), 2) if lat else 0,
               "total_bedrock_cost_usd": round(sum(r["cost_usd"] for r in results), 5)}
    with open(path_base + ".json", "w") as f:
        json.dump({"summary": summary, "results": results}, f, indent=2, default=str)
    lines = [f"# AUTOAI evaluation run - {summary['run_at_utc']}", "",
             f"Mode: `{mode}` | Pass rate: **{passed}/{len(results)} ({summary['pass_rate']:.0%})** | "
             f"Turn latency p50 {summary['turn_latency_p50_s']} s, p90 {summary['turn_latency_p90_s']} s | "
             f"Bedrock cost for the run ${summary['total_bedrock_cost_usd']}", "",
             "| ID | Category | Result | Final Tool | Turns | Max turn latency (s) | Cost (USD) | Contact ID |",
             "|---|---|---|---|---|---|---|---|"]
    for r in results:
        lines.append(f"| {r['id']} | {r['category']} | {'PASS' if r['passed'] else '**FAIL**'} | {r['final_tool']} | "
                     f"{len(r['transcript'])} | {max(r['turn_latency_s'] or [0])} | {r['cost_usd']:.5f} | `{r['contact_id']}` |")
    lines += ["", "## Transcripts", ""]
    for r in results:
        lines.append(f"### {r['id']} - {r['category']} - {'PASS' if r['passed'] else 'FAIL'}")
        for t in r["transcript"]:
            lines.append(f"- **Caller:** {t['caller']}\n  - **AUTOAI** ({t['latency_s']} s, {t['dialog']}): {t['autoai']}")
        for c in r["checks"]:
            lines.append(f"- {'OK' if c['ok'] else 'FAILED'}: {c['detail']}")
        lines.append("")
    failed = [r for r in results if not r["passed"]]
    lines += ["## Failure analysis (fill in for each failed scenario)", ""]
    for r in failed:
        lines += [f"### {r['id']} - {r['category']}",
                  f"- Trace: `scripts/trace_call.sh {r['contact_id']}`",
                  "- Observed: <what AUTOAI did>", "- Root cause: <prompt / tool / guardrail / Lex NLU / data>",
                  "- Fix applied: <change + file>", "- Re-run result: <PASS/FAIL, date>", ""]
    if not failed:
        lines.append("All scenarios passed in this run.")
    with open(path_base + ".md", "w") as f:
        f.write("\n".join(lines) + "\n")
    return summary


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--mode", choices=["lex", "bridge"], default="lex")
    ap.add_argument("--only", nargs="*", help="scenario ids to run")
    ap.add_argument("--reset", action="store_true", help="restore seed data first")
    args = ap.parse_args()

    if args.reset:
        subprocess.run(["bash", os.path.join(ROOT, "scripts", "reset_demo_data.sh"), "--yes", "--keep-metrics"], check=True)
    with open(os.path.join(ROOT, "eval", "scenarios.json")) as f:
        scenarios = json.load(f)["scenarios"]
    if args.only:
        scenarios = [s for s in scenarios if s["id"] in set(args.only)]
    runner = Runner(tf_outputs(), args.mode)
    results = []
    for sc in scenarios:
        print(f"{sc['id']} {sc['category']} ...", end=" ", flush=True)
        r = runner.run(sc)
        results.append(r)
        print("PASS" if r["passed"] else "FAIL", f"({r['final_tool']}, {r['turn_latency_s']} s)")
        for c in r["checks"]:
            if not c["ok"]:
                print("   -", c["detail"])
    os.makedirs(os.path.join(ROOT, "eval", "results"), exist_ok=True)
    base = os.path.join(ROOT, "eval", "results", dt.datetime.now(dt.timezone.utc).strftime("%Y%m%dT%H%M%SZ"))
    s = write_report(results, args.mode, base)
    print(f"\n{s['passed']}/{s['scenarios']} passed ({s['pass_rate']:.0%}); p50 {s['turn_latency_p50_s']} s, "
          f"p90 {s['turn_latency_p90_s']} s; Bedrock ${s['total_bedrock_cost_usd']}\nreport: {base}.md")
    return 0 if s["passed"] == s["scenarios"] else 1


if __name__ == "__main__":
    sys.exit(main())
