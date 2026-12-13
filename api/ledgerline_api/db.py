"""Pool de conexões + transação por requisição com o tenant em SET LOCAL."""
from __future__ import annotations

import os
import random
import time
from collections.abc import Callable
from typing import TypeVar

import psycopg
from psycopg.rows import dict_row
from psycopg_pool import ConnectionPool

T = TypeVar("T")
RETRYABLE = {"40001", "40P01"}  # serialization_failure, deadlock_detected

APP_DATABASE_URL = os.environ.get(
    "APP_DATABASE_URL", "postgres://ledger_api:ledger_api@localhost:5432/ledgerline?sslmode=disable"
)

pool = ConnectionPool(
    APP_DATABASE_URL,
    min_size=int(os.environ.get("POOL_MIN", "4")),
    max_size=int(os.environ.get("POOL_MAX", "20")),
    kwargs={"row_factory": dict_row, "application_name": "ledgerline-api"},
    open=False,
)


def in_tenant_tx(tenant_id: str, fn: Callable[[psycopg.Connection], T], max_attempts: int = 5) -> T:
    """Executa fn numa transação do tenant, repetindo em 40001/40P01 com backoff."""
    for attempt in range(1, max_attempts + 1):
        try:
            with pool.connection() as conn, conn.transaction():
                # set_config(..., true) == SET LOCAL: morre com a transação,
                # nunca vaza para a próxima requisição que pegar esta conexão.
                conn.execute("SELECT set_config('app.tenant_id', %s, true)", (tenant_id,))
                return fn(conn)
        except psycopg.Error as exc:
            if exc.sqlstate not in RETRYABLE or attempt == max_attempts:
                raise
            time.sleep(0.005 * 2 ** (attempt - 1) * random.uniform(0.5, 1.5))
    raise AssertionError("unreachable")
