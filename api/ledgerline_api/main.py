"""Ledgerline API.

Autenticação está fora do escopo: o tenant chega no header X-Tenant-Id (em
produção viria de um token assinado). A API conecta como ledger_api, que só
tem EXECUTE nas funções do schema ledger e está sujeito a RLS.
"""
from __future__ import annotations

import uuid
from contextlib import asynccontextmanager
from datetime import datetime
from typing import Annotated, Literal

import psycopg
from fastapi import Depends, FastAPI, Header, HTTPException, Query
from psycopg.types.json import Jsonb
from pydantic import BaseModel, Field, model_validator

from .db import in_tenant_tx, pool
from .errors import db_error_handler


@asynccontextmanager
async def lifespan(_: FastAPI):
    pool.open(wait=True)
    yield
    pool.close()


app = FastAPI(title="ledgerline", version="1.0.0", lifespan=lifespan)
app.add_exception_handler(psycopg.Error, db_error_handler)


def tenant(x_tenant_id: Annotated[uuid.UUID, Header()]) -> str:
    return str(x_tenant_id)


Tenant = Annotated[str, Depends(tenant)]


# ---------- schemas ----------
class AccountIn(BaseModel):
    code: str
    name: str
    kind: Literal["asset", "liability", "equity", "revenue", "expense"]
    currency: str = Field(pattern=r"^[A-Z]{3}$")
    allow_negative: bool = False


class PostingIn(BaseModel):
    account: str | None = None
    account_id: uuid.UUID | None = None
    amount: int  # centavos; débito > 0, crédito < 0

    @model_validator(mode="after")
    def one_ref(self):
        if (self.account is None) == (self.account_id is None):
            raise ValueError("informe exatamente um de account ou account_id")
        return self


class EntryIn(BaseModel):
    description: str | None = None
    postings: list[PostingIn] = Field(min_length=2)


class ReverseIn(BaseModel):
    description: str | None = None


# ---------- rotas ----------
@app.get("/healthz")
def healthz() -> dict:
    with pool.connection() as conn:
        conn.execute("SELECT 1")
    return {"ok": True}


@app.post("/accounts", status_code=201)
def open_account(body: AccountIn, tenant_id: Tenant) -> dict:
    def run(conn):
        row = conn.execute(
            "SELECT ledger.open_account(%s, %s, %s, %s, %s) AS account_id",
            (body.code, body.name, body.kind, body.currency, body.allow_negative),
        ).fetchone()
        return {"account_id": str(row["account_id"]), "code": body.code}

    return in_tenant_tx(tenant_id, run)


@app.post("/entries", status_code=201)
def post_entry(
    body: EntryIn,
    tenant_id: Tenant,
    idempotency_key: Annotated[str | None, Header(max_length=200)] = None,
) -> dict:
    payload = body.model_dump(mode="json", exclude_none=True)
    for p in payload["postings"]:
        p.pop("account_id" if "account" in p else "account", None)

    def run(conn):
        row = conn.execute(
            "SELECT ledger.post_entry(%s, %s) AS entry_id", (Jsonb(payload), idempotency_key)
        ).fetchone()
        return {"entry_id": str(row["entry_id"])}

    return in_tenant_tx(tenant_id, run)


@app.post("/entries/{entry_id}/reverse", status_code=201)
def reverse_entry(entry_id: uuid.UUID, tenant_id: Tenant, body: ReverseIn | None = None) -> dict:
    def run(conn):
        row = conn.execute(
            "SELECT ledger.reverse_entry(%s, %s) AS entry_id",
            (entry_id, body.description if body else None),
        ).fetchone()
        return {"entry_id": str(row["entry_id"]), "reverses": str(entry_id)}

    return in_tenant_tx(tenant_id, run)


@app.get("/accounts/{account_id}/balance")
def balance(account_id: uuid.UUID, tenant_id: Tenant, at: datetime | None = None) -> dict:
    def run(conn):
        row = conn.execute(
            "SELECT ledger.balance_at(%s, coalesce(%s, now())) AS balance, coalesce(%s, now()) AS at",
            (account_id, at, at),
        ).fetchone()
        return {"account_id": str(account_id), "at": row["at"].isoformat(), "balance": row["balance"]}

    return in_tenant_tx(tenant_id, run)


@app.get("/accounts/{account_id}/statement")
def statement(
    account_id: uuid.UUID,
    tenant_id: Tenant,
    from_: Annotated[datetime, Query(alias="from")],
    to: datetime | None = None,
) -> dict:
    def run(conn):
        rows = conn.execute(
            "SELECT * FROM ledger.account_statement(%s, %s, coalesce(%s, now()))",
            (account_id, from_, to),
        ).fetchall()
        return [
            {**r, "entry_id": str(r["entry_id"]), "posted_at": r["posted_at"].isoformat()} for r in rows
        ]

    return {"account_id": str(account_id), "lines": in_tenant_tx(tenant_id, run)}


@app.get("/reports/trial-balance")
def trial_balance(tenant_id: Tenant, at: datetime | None = None) -> dict:
    def run(conn):
        return conn.execute("SELECT * FROM ledger.trial_balance(%s)", (at,)).fetchall()

    rows = in_tenant_tx(tenant_id, run)
    totals: dict[str, dict[str, int]] = {}
    for r in rows:
        t = totals.setdefault(r["currency"], {"debit": 0, "credit": 0})
        t["debit"] += r["debit"]
        t["credit"] += r["credit"]
    if any(t["debit"] != t["credit"] for t in totals.values()):  # nunca deveria acontecer
        raise HTTPException(500, "trial balance does not balance")
    return {
        "accounts": [{**r, "account_id": str(r["account_id"])} for r in rows],
        "totals": totals,
    }


@app.get("/reports/reconciliation")
def reconciliation(tenant_id: Tenant) -> dict:
    rows = in_tenant_tx(tenant_id, lambda c: c.execute("SELECT * FROM ledger.reconcile_balances()").fetchall())
    return {"ok": not rows, "divergences": [{**r, "account_id": str(r["account_id"])} for r in rows]}
