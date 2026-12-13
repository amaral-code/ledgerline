import uuid

import pytest
from fastapi.testclient import TestClient
from ledgerline_api.main import app


@pytest.fixture(scope="session")
def client():
    with TestClient(app) as c:
        yield c


@pytest.fixture
def tenant(client):
    """Tenant novo por teste, com plano de contas mínimo."""
    t = str(uuid.uuid4())
    h = {"X-Tenant-Id": t}
    accounts = [
        ("bank", "Banco", "asset", True),
        ("wallet:ana", "Carteira Ana", "liability", False),
        ("wallet:bia", "Carteira Bia", "liability", False),
        ("fees", "Tarifas", "revenue", False),
    ]
    ids = {}
    for code, name, kind, neg in accounts:
        r = client.post("/accounts", headers=h, json={
            "code": code, "name": name, "kind": kind, "currency": "BRL", "allow_negative": neg,
        })
        assert r.status_code == 201, r.text
        ids[code] = r.json()["account_id"]
    return {"headers": h, "ids": ids}


def deposit(client, tenant, wallet, amount, key=None):
    headers = dict(tenant["headers"])
    if key:
        headers["Idempotency-Key"] = key
    return client.post("/entries", headers=headers, json={
        "description": f"depósito {wallet}",
        "postings": [{"account": "bank", "amount": amount}, {"account": wallet, "amount": -amount}],
    })
