import pytest

from conftest import load_module


scope = load_module("check_plan", "scripts/check_plan.py")


def resource(kind, before, actions):
    return {"address": f"{kind}.test", "type": kind, "mode": "managed",
            "change": {"before": before, "actions": actions}}


def test_destroy_requires_owned_parent_for_untagged_association():
    number = resource("aws_connect_phone_number", {"tags_all": scope.TAGS, "id": "ours"}, ["delete"])
    link = resource("aws_connect_phone_number_contact_flow_association", {"phone_number_id": "ours"}, ["delete"])
    plan = {"resource_changes": [number, link]}
    scope.check(plan, "destroy")
    link["change"]["before"]["phone_number_id"] = "peer"
    with pytest.raises(ValueError, match="Cannot verify"):
        scope.check(plan, "destroy")


def test_destroy_refuses_owner_mismatch_even_with_project_tag():
    item = resource("aws_instance", {"tags_all": {**scope.TAGS, "Owner": "peer"}}, ["delete"])
    with pytest.raises(ValueError, match="Cannot verify"):
        scope.check({"resource_changes": [item]}, "destroy")


@pytest.mark.parametrize("actions", [["update"], ["delete"], ["delete", "create"]])
def test_deploy_refuses_existing_resource_mutations(actions):
    with pytest.raises(ValueError, match="Unexpected deploy"):
        scope.check({"resource_changes": [resource("aws_instance", {}, actions)]}, "deploy")
