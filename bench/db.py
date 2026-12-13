"""Conexão e retry transacional compartilhados pelo bench e pela API.

run_in_tx executa `fn(conn)` numa transação com o tenant definido via
SET LOCAL e repete automaticamente em erros transitórios de concorrência:
  40001 serialization_failure (SERIALIZABLE/REPEATABLE READ)
  40P01 deadlock_detected
com backoff exponencial + jitter. Qualquer outro erro sobe na hora.
"""
from __future__ import annotations

import random
import time
from collections.abc import Callable
from typing import TypeVar

import psycopg
from psycopg import IsolationLevel

T = TypeVar("T")
RETRYABLE = {"40001", "40P01"}


def run_in_tx(
    conn: psycopg.Connection,
    tenant_id: str,
    fn: Callable[[psycopg.Connection], T],
    *,
    isolation: IsolationLevel | None = None,
    max_attempts: int = 8,
    base_delay: float = 0.005,
) -> T:
    for attempt in range(1, max_attempts + 1):
        try:
            if isolation is not None:
                conn.isolation_level = isolation
            with conn.transaction():
                conn.execute("SELECT set_config('app.tenant_id', %s, true)", (tenant_id,))
                return fn(conn)
        except psycopg.errors.Error as exc:
            if exc.sqlstate not in RETRYABLE or attempt == max_attempts:
                raise
            time.sleep(base_delay * (2 ** (attempt - 1)) * random.uniform(0.5, 1.5))
    raise AssertionError("unreachable")
