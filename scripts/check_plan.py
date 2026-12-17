"""Check a refreshed Terraform JSON plan without printing credentials or resource values."""
import json
import sys


TAGS = {"Owner": "reetwiz", "Project": "DriveWell-Auto-AUTOAI", "ManagedBy": "Terraform"}
# Resources without AWS tags must refer to a verified parent from the same plan.
PARENTS = {
    "aws_bedrock_guardrail_version": ("guardrail_arn", "aws_bedrock_guardrail", "guardrail_arn"),
    "aws_bedrockagentcore_gateway_target": ("gateway_identifier", "aws_bedrockagentcore_gateway", "gateway_id"),
    "aws_cloudwatch_event_target": ("rule", "aws_cloudwatch_event_rule", "name"),
    "aws_cloudwatch_log_metric_filter": ("log_group_name", "aws_cloudwatch_log_group", "name"),
    "aws_connect_lambda_function_association": ("instance_id", "aws_connect_instance", "id"),
    "aws_connect_phone_number_contact_flow_association": ("phone_number_id", "aws_connect_phone_number", "id"),
    "aws_dynamodb_table_item": ("table_name", "aws_dynamodb_table", "name"),
    "aws_ecr_lifecycle_policy": ("repository", "aws_ecr_repository", "name"),
    "aws_iam_role_policy": ("role", "aws_iam_role", "name"),
    "aws_iam_role_policy_attachment": ("role", "aws_iam_role", "name"),
    "aws_lambda_permission": ("function_name", "aws_lambda_function", "function_name"),
    "aws_route_table_association": ("route_table_id", "aws_route_table", "id"),
    "aws_sns_topic_subscription": ("topic_arn", "aws_sns_topic", "arn"),
}


def owned(values):
    tags = values.get("tags_all") or {}
    return all(tags.get(k) == v for k, v in TAGS.items())


def check(plan, operation):
    resources = [r for r in plan.get("resource_changes", []) if r["mode"] == "managed"]
    parents = [(r["type"], r["change"]["before"]) for r in resources if owned(r["change"]["before"] or {})]
    for r in resources:
        c, kind = r["change"], r["type"]
        actions = c["actions"]
        allowed = [["no-op"], ["delete"]] if operation == "destroy" else [["no-op"], ["create"]]
        if operation == "reviewed-update":
            allowed.append(["update"])
            if not kind.startswith("aws_"):
                allowed.extend([["delete", "create"], ["create", "delete"]])
        if actions not in allowed or c.get("importing"):
            raise ValueError(f"Unexpected {operation} action at {r['address']}: {actions}")
        if operation == "reviewed-update" and kind.startswith("aws_") and actions == ["update"]:
            if not owned(c["before"] or {}) or not owned(c["after"] or {}):
                raise ValueError(f"Update requires verified DriveWell tags before and after: {r['address']}")
        if operation != "destroy" or not kind.startswith("aws_") or actions == ["no-op"]:
            continue
        before = c["before"]
        if owned(before):
            continue
        if kind in PARENTS:
            key, parent_type, attr = PARENTS[kind]
            if before.get(key) and any(t == parent_type and p.get(attr) == before[key] for t, p in parents):
                continue
        if kind == "aws_cloudwatch_dashboard" and before.get("dashboard_name") == "reetwiz-DriveWell-AUTOAI":
            continue
        if kind == "aws_cloudwatch_query_definition" and before.get("name", "") in {
            "reetwiz-DriveWell/" + n for n in ("trace-call-by-contact-id", "token-cost-per-call", "tool-calls-and-failures", "escalations-and-cases")
        }:
            continue
        raise ValueError(f"Cannot verify DriveWell ownership of {r['address']}; no changes applied")


if __name__ == "__main__":
    if sys.argv[1:] not in (["deploy"], ["destroy"], ["reviewed-update"]):
        sys.exit("Expected deploy, destroy or reviewed-update")
    try:
        check(json.load(sys.stdin), sys.argv[1])
    except ValueError as exc:
        sys.exit(str(exc))
