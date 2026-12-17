"""DynamoDB-backed conversation state and per-call token cost accounting."""
import json
import os
import time
from decimal import Decimal

import boto3
from botocore.config import Config

_cfg = Config(connect_timeout=3, read_timeout=5, retries={"max_attempts": 2, "mode": "standard"})
_ddb = None
_cw = None


def _res():
    global _ddb
    if _ddb is None:
        _ddb = boto3.resource("dynamodb", config=_cfg)
    return _ddb


def load_session(session_id):
    item = _res().Table(os.environ["SESSIONS_TABLE"]).get_item(Key={"session_id": session_id}).get("Item")
    if not item:
        return None
    return json.loads(item["state"])


def save_session(session_id, state):
    ttl = int(time.time()) + int(os.environ.get("SESSION_TTL_SECONDS", "7200"))
    _res().Table(os.environ["SESSIONS_TABLE"]).put_item(
        Item={"session_id": session_id, "state": json.dumps(state, default=str), "expires_at": ttl}
    )


def turn_cost_usd(input_tokens, output_tokens):
    price_in = float(os.environ.get("PRICE_INPUT_PER_MTOK", "1.0"))
    price_out = float(os.environ.get("PRICE_OUTPUT_PER_MTOK", "5.0"))
    return input_tokens / 1_000_000 * price_in + output_tokens / 1_000_000 * price_out


def record_usage(contact_id, model_id, input_tokens, output_tokens, latency_ms, guardrail_blocked):
    """Accumulate per-call tokens and cost, separate from AWS monthly billing,
    and publish CloudWatch metrics for dashboards and the cost alarm."""
    cost = turn_cost_usd(input_tokens, output_tokens)
    try:
        _res().Table(os.environ["CALL_METRICS_TABLE"]).update_item(
            Key={"contact_id": contact_id},
            UpdateExpression=("ADD input_tokens :i, output_tokens :o, cost_usd :c, turns :one, guardrail_blocks :g "
                              "SET model_id = :m, updated_at = :t"),
            ExpressionAttributeValues={
                ":i": input_tokens, ":o": output_tokens, ":c": Decimal(str(round(cost, 8))), ":one": 1,
                ":g": 1 if guardrail_blocked else 0, ":m": model_id, ":t": int(time.time()),
            },
        )
    except Exception as exc:  # noqa: BLE001 - metrics must never break a call
        print(json.dumps({"event": "metrics_ddb_error", "contact_id": contact_id, "error": str(exc)}))
    global _cw
    try:
        if _cw is None:
            _cw = boto3.client("cloudwatch", config=_cfg)
        dims = [{"Name": "Service", "Value": "AUTOAI"}]
        _cw.put_metric_data(Namespace=os.environ.get("METRIC_NAMESPACE", "DriveWell/AUTOAI"), MetricData=[
            {"MetricName": "InputTokens", "Dimensions": dims, "Value": input_tokens, "Unit": "Count"},
            {"MetricName": "OutputTokens", "Dimensions": dims, "Value": output_tokens, "Unit": "Count"},
            {"MetricName": "TurnCostUSD", "Dimensions": dims, "Value": cost, "Unit": "None"},
            {"MetricName": "TurnLatencyMs", "Dimensions": dims, "Value": latency_ms, "Unit": "Milliseconds"},
            {"MetricName": "GuardrailBlocks", "Dimensions": dims, "Value": 1 if guardrail_blocked else 0, "Unit": "Count"},
        ])
    except Exception as exc:  # noqa: BLE001
        print(json.dumps({"event": "metrics_cw_error", "contact_id": contact_id, "error": str(exc)}))
    return cost
