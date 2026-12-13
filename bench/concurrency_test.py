"""Teste de concorrência: N workers transferindo entre as MESMAS M contas.

Ao final verifica, direto no banco:
  1. soma global dos postings do tenant = 0
  2. todo lançamento soma 0
  3. nenhuma carteira (allow_negative = false) ficou negativa
  4. account_balances = soma dos postings, conta a conta
  5. dinheiro conservado: soma das carteiras = total depositado

Uso: python bench/concurrency_test.py --workers 50 --accounts 10 --seconds 60
Conexão: DATABASE_URL (superusuário). Os workers fazem SET ROLE app_rw,
ou seja, rodam com os mesmos privilégios da API.
"""
from __future__ import annotations

import argparse
import json
import os
import random
import statistics
import sys
import threading
import time
import uuid
from pathlib import Path

import psycopg

sys.path.insert(0, str(Path(__file__).resolve().parent))
from db import run_in_tx  # noqa: E402

DEPOSIT = 100_000  # R$ 1.000,00 por carteira


def setup(dsn: str, tenant: str, n_accounts: int) -> list[str]:
    wallets = [f"wallet:{i:02d}" for i in range(n_accounts)]
    with psycopg.connect(dsn, autocommit=True) as conn:
        conn.execute("SET ROLE app_rw")  # nem o setup escreve direto nas tabelas
        conn.execute("RESET ROLE")       # ...exceto contas, que não têm função pública ainda
        with conn.transaction():
            conn.execute("SELECT set_config('app.tenant_id', %s, true)", (tenant,))
            conn.execute(
                "INSERT INTO ledger.accounts (tenant_id, code, name, kind, currency, allow_negative) "
                "VALUES (%s, 'bank', 'Banco', 'asset', 'BRL', false)", (tenant,))
            for w in wallets:
                conn.execute(
                    "INSERT INTO ledger.accounts (tenant_id, code, name, kind, currency) "
                    "VALUES (%s, %s, %s, 'liability', 'BRL')", (tenant, w, w))
        conn.execute("SET ROLE app_rw")
        for w in wallets:
            payload = {"description": f"depósito inicial {w}",
                       "postings": [{"account": "bank", "amount": DEPOSIT},
                                    {"account": w, "amount": -DEPOSIT}]}
            run_in_tx(conn, tenant, lambda c, p=payload: c.execute(
                "SELECT ledger.post_entry(%s::jsonb)", (json.dumps(p),)))
    return wallets


def worker(dsn: str, tenant: str, wallets: list[str], deadline: float, stats: dict, lock: threading.Lock):
    ok = rejected = errors = 0
    lat: list[float] = []
    rnd = random.Random()
    with psycopg.connect(dsn, autocommit=True) as conn:
        conn.execute("SET ROLE app_rw")
        while time.monotonic() < deadline:
            src, dst = rnd.sample(wallets, 2)
            amount = rnd.randint(1, 30_000)
            # dinheiro sai de src (débito no passivo) e entra em dst (crédito)
            payload = json.dumps({"postings": [{"account": src, "amount": amount},
                                               {"account": dst, "amount": -amount}]})
            t0 = time.perf_counter()
            try:
                run_in_tx(conn, tenant, lambda c: c.execute("SELECT ledger.post_entry(%s::jsonb)", (payload,)))
                ok += 1
            except psycopg.errors.CheckViolation:
                rejected += 1          # saldo insuficiente: comportamento esperado
            except psycopg.Error as exc:
                errors += 1
                print(f"erro inesperado: {exc.sqlstate} {exc}", file=sys.stderr)
            lat.append((time.perf_counter() - t0) * 1000)
    with lock:
        stats["ok"] += ok
        stats["rejected"] += rejected
        stats["errors"] += errors
        stats["latencies"].extend(lat)


CHECKS = {
    "soma global = 0":
        "SELECT coalesce(sum(amount), 0) = 0 FROM ledger.postings WHERE tenant_id = %(t)s",
    "todo lançamento soma 0":
        "SELECT NOT EXISTS (SELECT 1 FROM ledger.postings WHERE tenant_id = %(t)s "
        "GROUP BY entry_id HAVING sum(amount) <> 0)",
    "nenhuma conta restrita negativa":
        "SELECT NOT EXISTS (SELECT 1 FROM ledger.account_balances "
        "WHERE tenant_id = %(t)s AND NOT allow_negative AND balance * normal_sign < 0)",
    "account_balances = soma dos postings":
        "SELECT NOT EXISTS (SELECT 1 FROM ledger.account_balances b LEFT JOIN "
        "(SELECT account_id, sum(amount) s FROM ledger.postings WHERE tenant_id = %(t)s GROUP BY 1) p "
        "USING (account_id) WHERE b.tenant_id = %(t)s AND b.balance <> coalesce(p.s, 0))",
    "dinheiro conservado nas carteiras":
        "SELECT -sum(b.balance) = %(total)s FROM ledger.account_balances b "
        "JOIN ledger.accounts a USING (account_id) WHERE a.tenant_id = %(t)s AND a.code LIKE 'wallet:%%'",
}


def verify(dsn: str, tenant: str, n_accounts: int) -> bool:
    ok = True
    with psycopg.connect(dsn, autocommit=True) as conn:
        for name, sql in CHECKS.items():
            passed = conn.execute(sql, {"t": tenant, "total": DEPOSIT * n_accounts}).fetchone()[0]
            print(f"  [{'ok' if passed else 'FALHOU'}] {name}")
            ok &= bool(passed)
    return ok


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--workers", type=int, default=50)
    ap.add_argument("--accounts", type=int, default=10)
    ap.add_argument("--seconds", type=float, default=60)
    ap.add_argument("--dsn", default=os.environ.get("DATABASE_URL"))
    args = ap.parse_args()

    tenant = str(uuid.uuid4())
    wallets = setup(args.dsn, tenant, args.accounts)
    stats = {"ok": 0, "rejected": 0, "errors": 0, "latencies": []}
    lock = threading.Lock()
    deadline = time.monotonic() + args.seconds
    threads = [threading.Thread(target=worker, args=(args.dsn, tenant, wallets, deadline, stats, lock))
               for _ in range(args.workers)]
    t0 = time.monotonic()
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    elapsed = time.monotonic() - t0

    lat = sorted(stats["latencies"])
    p = lambda q: lat[min(len(lat) - 1, int(q * len(lat)))] if lat else float("nan")  # noqa: E731
    print(f"{args.workers} workers × {args.accounts} contas × {elapsed:.0f}s (tenant {tenant})")
    print(f"  lançados={stats['ok']}  recusados_sem_saldo={stats['rejected']}  erros={stats['errors']}")
    print(f"  throughput={stats['ok'] / elapsed:.0f} lanç/s  p50={statistics.median(lat):.1f}ms  "
          f"p99={p(0.99):.1f}ms")
    passed = verify(args.dsn, tenant, args.accounts) and stats["errors"] == 0
    print("RESULTADO:", "PASSOU" if passed else "FALHOU")
    return 0 if passed else 1


if __name__ == "__main__":
    sys.exit(main())
