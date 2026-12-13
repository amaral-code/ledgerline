import uuid
from datetime import datetime, timedelta, timezone

from conftest import deposit


def balance(client, tenant, code, at=None):
    params = {"at": at} if at else {}
    r = client.get(f"/accounts/{tenant['ids'][code]}/balance", headers=tenant["headers"], params=params)
    assert r.status_code == 200, r.text
    return r.json()["balance"]


def test_post_entry_and_balance(client, tenant):
    r = deposit(client, tenant, "wallet:ana", 10_000)
    assert r.status_code == 201
    assert balance(client, tenant, "wallet:ana") == 10_000
    assert balance(client, tenant, "bank") == 10_000


def test_unbalanced_entry_is_422(client, tenant):
    r = client.post("/entries", headers=tenant["headers"], json={
        "postings": [{"account": "bank", "amount": 100}, {"account": "wallet:ana", "amount": -99}],
    })
    assert r.status_code == 422
    assert r.json()["error"]["sqlstate"] == "23514"


def test_overdraft_is_422_and_nothing_written(client, tenant):
    deposit(client, tenant, "wallet:ana", 1_000)
    r = client.post("/entries", headers=tenant["headers"], json={
        "postings": [{"account": "wallet:ana", "amount": 5_000}, {"account": "wallet:bia", "amount": -5_000}],
    })
    assert r.status_code == 422
    assert balance(client, tenant, "wallet:ana") == 1_000
    assert balance(client, tenant, "wallet:bia") == 0


def test_idempotent_replay_returns_same_entry(client, tenant):
    a = deposit(client, tenant, "wallet:ana", 500, key="dep-1")
    b = deposit(client, tenant, "wallet:ana", 500, key="dep-1")
    assert a.status_code == b.status_code == 201
    assert a.json()["entry_id"] == b.json()["entry_id"]
    assert balance(client, tenant, "wallet:ana") == 500


def test_idempotency_key_with_other_payload_is_409(client, tenant):
    deposit(client, tenant, "wallet:ana", 500, key="dep-2")
    r = deposit(client, tenant, "wallet:ana", 600, key="dep-2")
    assert r.status_code == 409
    assert r.json()["error"]["sqlstate"] == "LG409"


def test_reverse_entry_restores_balance_and_only_once(client, tenant):
    entry = deposit(client, tenant, "wallet:ana", 700).json()["entry_id"]
    r = client.post(f"/entries/{entry}/reverse", headers=tenant["headers"], json={"description": "erro"})
    assert r.status_code == 201
    assert balance(client, tenant, "wallet:ana") == 0
    again = client.post(f"/entries/{entry}/reverse", headers=tenant["headers"])
    assert again.status_code == 409


def test_unknown_entry_is_404(client, tenant):
    r = client.post(f"/entries/{uuid.uuid4()}/reverse", headers=tenant["headers"])
    assert r.status_code == 404


def test_other_tenant_cannot_see_account(client, tenant):
    other = {"X-Tenant-Id": str(uuid.uuid4())}
    r = client.get(f"/accounts/{tenant['ids']['bank']}/balance", headers=other)
    assert r.status_code == 404


def test_missing_tenant_header_is_rejected(client, tenant):
    r = client.get(f"/accounts/{tenant['ids']['bank']}/balance")
    assert r.status_code == 422  # validação do FastAPI: header obrigatório


def test_unknown_account_is_404(client, tenant):
    r = client.post("/entries", headers=tenant["headers"], json={
        "postings": [{"account": "nao-existe", "amount": 1}, {"account": "bank", "amount": -1}],
    })
    assert r.status_code == 404  # conta inexistente: P0002


def test_balance_at_past_instant(client, tenant):
    before = datetime.now(timezone.utc) - timedelta(seconds=1)
    deposit(client, tenant, "wallet:ana", 300)
    assert balance(client, tenant, "wallet:ana", at=before.isoformat()) == 0
    assert balance(client, tenant, "wallet:ana") == 300


def test_trial_balance_balances(client, tenant):
    deposit(client, tenant, "wallet:ana", 1_000)
    deposit(client, tenant, "wallet:bia", 2_500)
    client.post("/entries", headers=tenant["headers"], json={
        "description": "tarifa",
        "postings": [{"account": "wallet:bia", "amount": 100}, {"account": "fees", "amount": -100}],
    })
    r = client.get("/reports/trial-balance", headers=tenant["headers"])
    assert r.status_code == 200
    body = r.json()
    assert body["totals"]["BRL"] == {"debit": 3_500, "credit": 3_500}
    by_code = {a["code"]: a for a in body["accounts"]}
    assert by_code["fees"]["credit"] == 100


def test_statement_running_balance(client, tenant):
    start = (datetime.now(timezone.utc) - timedelta(seconds=1)).isoformat()
    for amount in (100, 200, 300):
        deposit(client, tenant, "wallet:ana", amount)
    r = client.get(f"/accounts/{tenant['ids']['wallet:ana']}/statement",
                   headers=tenant["headers"], params={"from": start})
    assert r.status_code == 200
    assert [ln["running_balance"] for ln in r.json()["lines"]] == [100, 300, 600]


def test_reconciliation_ok(client, tenant):
    deposit(client, tenant, "wallet:ana", 1_000)
    r = client.get("/reports/reconciliation", headers=tenant["headers"])
    assert r.json() == {"ok": True, "divergences": []}
