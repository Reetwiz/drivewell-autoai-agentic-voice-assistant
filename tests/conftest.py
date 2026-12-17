import importlib.util
import json
import os
import sys

import pytest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "lambdas", "common"))
sys.path.insert(0, os.path.join(ROOT, "agent", "app"))

os.environ.setdefault("AWS_DEFAULT_REGION", "ap-southeast-1")
os.environ.setdefault("AWS_REGION", "ap-southeast-1")
os.environ.setdefault("AWS_ACCESS_KEY_ID", "testing")
os.environ.setdefault("AWS_SECRET_ACCESS_KEY", "testing")
os.environ.pop("AWS_SESSION_TOKEN", None)
os.environ.pop("AWS_PROFILE", None)

SEED = json.load(open(os.path.join(ROOT, "terraform", "seed", "seed_data.json")))
NUMERIC = {"year", "mileage_km", "warranty_km_limit", "price_sgd", "duration_minutes", "year_from", "year_to"}
TABLES = {
    "CUSTOMERS_TABLE": ("t-customers", "phone", None, []),
    "VEHICLES_TABLE": ("t-vehicles", "plate", None, []),
    "SERVICES_TABLE": ("t-services", "service_code", None, []),
    "RECALLS_TABLE": ("t-recalls", "recall_id", None, []),
    "JOBS_TABLE": ("t-jobs", "job_id", None, ["plate"]),
    "APPOINTMENTS_TABLE": ("t-appointments", "appointment_id", None, ["plate", "slot"]),
    "CALL_OUTCOMES_TABLE": ("t-outcomes", "contact_id", "logged_at", []),
}
SEED_FOR = {"CUSTOMERS_TABLE": "customers", "VEHICLES_TABLE": "vehicles", "SERVICES_TABLE": "services",
            "RECALLS_TABLE": "recalls", "JOBS_TABLE": "jobs", "APPOINTMENTS_TABLE": "appointments"}


def load_module(name, rel_path):
    """Import a handler.py under a unique module name (every Lambda file is called handler.py)."""
    spec = importlib.util.spec_from_file_location(name, os.path.join(ROOT, rel_path))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


@pytest.fixture
def ddb_tables(monkeypatch):
    """Moto DynamoDB with the same keys/GSIs as terraform/dynamodb.tf, seeded like Terraform does."""
    import boto3
    from decimal import Decimal
    from moto import mock_aws

    with mock_aws():
        ddb = boto3.resource("dynamodb", region_name="ap-southeast-1")
        for env, (name, pk, sk, gsis) in TABLES.items():
            attrs = {pk, *([sk] if sk else []), *gsis}
            ddb.create_table(
                TableName=name, BillingMode="PAY_PER_REQUEST",
                KeySchema=[{"AttributeName": pk, "KeyType": "HASH"}] + ([{"AttributeName": sk, "KeyType": "RANGE"}] if sk else []),
                AttributeDefinitions=[{"AttributeName": a, "AttributeType": "S"} for a in attrs],
                **({"GlobalSecondaryIndexes": [{"IndexName": f"{g}-index", "KeySchema": [{"AttributeName": g, "KeyType": "HASH"}],
                                                "Projection": {"ProjectionType": "ALL"}} for g in gsis]} if gsis else {}),
            )
            monkeypatch.setenv(env, name)
            for item in SEED.get(SEED_FOR.get(env, ""), []):
                ddb.Table(name).put_item(Item={k: (Decimal(str(v)) if k in NUMERIC else str(v)) for k, v in item.items()})
        yield ddb
