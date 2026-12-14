# Ledgerline

[![ci](https://github.com/amaral-code/ledgerline/actions/workflows/ci.yml/badge.svg)](https://github.com/amaral-code/ledgerline/actions/workflows/ci.yml)

**Ledger de partidas dobradas em PostgreSQL: as invariantes são garantidas pelo banco.**

Um ledger é o coração de qualquer fintech: contas, lançamentos e saldos que nunca podem ficar errados.
Aqui **o próprio PostgreSQL** garante que:

- todo lançamento soma zero (validado no `COMMIT`);
- contas marcadas como "sem saldo negativo" nunca ficam negativas, mesmo sob concorrência;
- a mesma requisição nunca é lançada duas vezes (idempotência);
- um tenant nunca enxerga os dados de outro (Row-Level Security);
- nada é apagado ou editado: correção só por estorno.

A API é fina de propósito. Toda regra crítica mora em SQL e é provada com testes pgTAP.

## Em 1 minuto (só precisa de Docker)

```bash
git clone https://github.com/amaral-code/ledgerline && cd ledgerline
make stack   # docker compose: postgres → migrações → API em http://localhost:8000 (docs em /docs)
make demo    # tour pela API: cada garantia do banco aparecendo como status HTTP
```

<details><summary>Saída do <code>make demo</code> (a mesma que o CI confere a cada push)</summary>

```
▶ Plano de contas do tenant 07b04e87…
  HTTP 201  {"account_id":"35bcbdaf…","code":"bank"}
  HTTP 201  {"account_id":"76ce9408…","code":"wallet:ana"}
  HTTP 201  {"account_id":"22dff697…","code":"wallet:bia"}
  HTTP 201  {"account_id":"4c5434c6…","code":"fees"}

▶ Depósito de R$ 100,00 na Ana, com Idempotency-Key
  HTTP 201  {"entry_id":"063b1903…"}

▶ Mesma requisição de novo (retry do cliente): devolve o MESMO entry_id, nada duplica
  HTTP 201  {"entry_id":"063b1903…"}

▶ Mesma chave com outro valor: 409
  HTTP 409  {"error":{"sqlstate":"LG409","message":"idempotency key \"pix-001\" was already used with a different payload"}}

▶ Lançamento desbalanceado (débito 100, crédito 99): 422, vindo do banco
  HTTP 422  {"error":{"sqlstate":"23514","message":"entry is unbalanced (sum = 1)"}}

▶ Transferência maior que o saldo: 422 (CHECK em account_balances)
  HTTP 422  {"error":{"sqlstate":"23514","message":"new row for relation \"account_balances\" violates check constraint \"account_balances_no_negative\""}}

▶ Transferência válida de R$ 30,00 + tarifa de R$ 1,00
  HTTP 201  {"entry_id":"801541d9…"}

▶ Saldo da Ana
  HTTP 200  {"account_id":"76ce9408…","at":"2026-12-14T02:11:26.253488+00:00","balance":6900}

▶ Estorno da transferência, e tentativa de estornar de novo
  HTTP 201  {"entry_id":"18f06765…","reverses":"801541d9…"}
  HTTP 409  {"error":{"sqlstate":"23505","message":"entry 801541d9… was already reversed"}}

▶ Outro tenant tentando ler a conta da Ana: 404 (RLS)
  HTTP 404  {"error":{"sqlstate":"P0002","message":"account 76ce9408… not found"}}

▶ Balancete: débitos = créditos
  HTTP 200  {"accounts":[{"account_id":"35bcbdaf…","code":"bank","kind":"asset","currency":"BRL","debit":10000,"credit":0},{"account_id":"76ce9408…","code":"wallet:ana","kind":"liability","currency":"BRL","debit":0,"credit":10000}],"totals":{"BRL":{"debit":10000,"credit":10000}}}

▶ Conciliação: saldos materializados = soma dos lançamentos
  HTTP 200  {"ok":true,"divergences":[]}

✓ todas as garantias conferidas
```
</details>

## Arquitetura

```
client ──HTTP──▶ API (sem regra de negócio)
                   │  SET LOCAL app.tenant_id = '...'
                   ▼
┌──────────────────── PostgreSQL 16 ─────────────────────┐
│ schema ledger                                           │
│   accounts ──< postings >── journal_entries             │
│                  │ (particionada por mês)               │
│   balance_snapshots   idempotency_keys   audit_log      │
│ funções: post_entry(), reverse_entry(), balance_at()    │
│ RLS por tenant_id · constraint triggers deferidos       │
└─────────────────────────────────────────────────────────┘
```

```mermaid
erDiagram
    accounts ||--o{ postings : "movimenta"
    journal_entries ||--|{ postings : "tem 2+ linhas"
    journal_entries |o--o| journal_entries : "estorna"
    accounts {
        uuid account_id PK
        uuid tenant_id
        text code
        text kind
        char currency
        bool allow_negative
    }
    journal_entries {
        uuid entry_id PK
        uuid tenant_id
        timestamptz posted_at
        uuid reverses FK
    }
    postings {
        bigint posting_id PK
        timestamptz posted_at PK
        uuid entry_id FK
        uuid account_id FK
        bigint amount
    }
```

- Valores em `bigint` de unidades mínimas, mais `currency char(3)`. Nada de `float` ([ADR 0001](docs/adr/0001-store-money-as-bigint-minor-units.md)).
- `postings` é particionada por mês (`RANGE (posted_at)`).
- FKs compostas com `tenant_id`: o banco impede que uma linha de um tenant aponte para a conta de outro.

## Usando (SQL)

```sql
BEGIN;
SET LOCAL app.tenant_id = '00000000-0000-0000-0000-0000000000a1';

SELECT ledger.post_entry('{
  "description": "Depósito via Pix",
  "postings": [
    {"account": "bank",       "amount":  1000},
    {"account": "wallet:ana", "amount": -1000}
  ]
}');                                   -- débito > 0, crédito < 0, em centavos

SELECT ledger.reverse_entry('<entry_id>');   -- correção só por estorno
COMMIT;
```

| Invariante | Quem garante |
|---|---|
| Lançamento soma zero, 2+ linhas, uma moeda | `CONSTRAINT TRIGGER` deferido (no `COMMIT`) + validação em `post_entry` |
| Saldo natural ≥ 0 em contas restritas | `CHECK` em `account_balances`, atualizada por trigger |
| Sem deadlock em transferências cruzadas | `post_entry` trava saldos em ordem de `account_id` |
| Nada é editado ou apagado | triggers `BEFORE UPDATE/DELETE/TRUNCATE` |
| Estorno único | índice único parcial em `journal_entries(reverses)` |
| Tenant só vê o que é dele | RLS habilitado **e forçado** em todas as tabelas |
| App não escreve direto nas tabelas | `app_rw` só tem `SELECT` + `EXECUTE`; funções `SECURITY DEFINER` |
| Requisição repetida não duplica | `idempotency_keys` com hash do payload (`LG409` se mudar) |

## Usando (HTTP)

A API ([`api/`](api/)) é uma camada fina: cada rota chama uma função `ledger.*` numa transação do tenant e
traduz o SQLSTATE em status HTTP ([ADR 0004](docs/adr/0004-thin-api-sqlstate-mapping.md)).

| Rota | Função | Erros |
|---|---|---|
| `POST /accounts` | `open_account` (idempotente por `code`) | 409 se o code existe com outros atributos |
| `POST /entries` + `Idempotency-Key` | `post_entry` | 422 desbalanceado/sem saldo · 409 chave reutilizada · 404 conta |
| `POST /entries/{id}/reverse` | `reverse_entry` | 404 · 409 já estornado |
| `GET /accounts/{id}/balance?at=` | `balance_at` | 404 (inclusive conta de outro tenant) |
| `GET /accounts/{id}/statement?from=&to=` | `account_statement` (saldo corrente com `sum() OVER`) | |
| `GET /reports/trial-balance?at=` | `trial_balance` (débitos = créditos por moeda) | |
| `GET /reports/reconciliation` | `reconcile_balances` (snapshot e saldo vs soma dos postings) | |

```bash
curl -s -X POST localhost:8000/entries \
  -H 'X-Tenant-Id: 00000000-0000-0000-0000-0000000000a1' -H 'Idempotency-Key: pix-123' \
  -d '{"description":"Pix","postings":[{"account":"bank","amount":1000},{"account":"wallet:ana","amount":-1000}]}'
# {"entry_id":"…"}   (repetir a chamada devolve o mesmo entry_id)
```

## Rodando (desenvolvimento)

```bash
make up      # só o Postgres 16 + pgTAP via docker compose
make db      # migrações (dbmate) + funções
make test    # testes pgTAP (76 casos)
make api     # API em :8000
make test-api  # testes de integração (pytest, 14 casos)
make load    # k6 contra a API
```

Requisitos: Docker, [dbmate](https://github.com/amacneil/dbmate) e `pg_prove` (pacote `libtap-parser-sourcehandler-pgtap-perl`).

## Benchmarks

Máquina: 4 vCPU, 15 GB RAM, Postgres 16 local, `synchronous_commit=on`.
Base: **20.158.342 postings** (10 M lançamentos em 12 meses, 1.001 contas, 6,3 GB) carregados por
[`db/seed/load_history.sql`](db/seed/load_history.sql), mais 392 mil snapshots diários.

| Cenário | Comando | Resultado |
|---|---|---|
| `post_entry` (transferência entre 2 de 1.000 carteiras) | `pgbench -c 16 -j 4 -T 30 -f bench/post_entry.pgbench` | **1.700 tps**, p50 8,9 ms, p99 19,3 ms, 0 falhas |
| `balance_at` (carteira e instante aleatórios nas últimas 24 h) | `pgbench -c 8 -j 4 -T 30 -f bench/balance_at.pgbench` | **7.700–8.300 tps**, p50 0,88 ms, **p99 2,4–3,0 ms** em 2 rodadas (meta: < 5 ms) |
| Concorrência: 50 workers × 10 carteiras × 30 s | `python bench/concurrency_test.py` | 25.786 lançamentos, 3.550 recusados por saldo, **0 erros**, 5/5 invariantes ok |
| API, 300 req/s por 60 s (80% transferências, 20% saldos) | `make load` | 18.000 req, **0 falhas**, transferência p99 **16,9 ms**, saldo p99 8,4 ms (SLO: 150 / 50 ms) |
| API, 600 req/s | `make load RATE=600` | 0 falhas, mas p99 de 370 ms: SLO estourado (k6, API e Postgres dividindo 4 vCPU) |
| Conciliação completa do tenant de 20 M | `reconcile_balances()` | 2 min 20 s, 0 divergências (job noturno, não rota quente) |

Por que `balance_at` fica em ~1 ms com 20 M linhas: o snapshot diário limita o delta a um dia, o
`posted_at` no filtro poda 16 de 17 partições, e o índice covering `(account_id, posted_at) INCLUDE (amount)`
responde com **Index Only Scan** (0 heap fetches):

```
Append (actual rows=46)
  Subplans Removed: 16
  ->  Index Only Scan using postings_2026_12_account_id_posted_at_amount_idx
        Heap Fetches: 0
Execution Time: 0.214 ms
```

**Bug achado pelo benchmark:** a primeira conciliação acusou 1.000 carteiras com o snapshot de D-1 zerado.
O snapshot tinha sido tirado *durante* a carga retroativa e o `ON CONFLICT DO NOTHING` o preservou. A carga
agora invalida os snapshots do tenant antes de refazê-los (`fix(seed)` no histórico).

O CI roda o teste de concorrência 10× seguidas e um pgbench curto em cada push (resultado no resumo do job).

## Decisões (ADRs)

| # | Decisão |
|---|---------|
| [0001](docs/adr/0001-store-money-as-bigint-minor-units.md) | Dinheiro como `bigint` em unidades mínimas |
| [0002](docs/adr/0002-rls-vs-schema-per-tenant.md) | Multi-tenant com RLS, não schema por tenant |
| [0003](docs/adr/0003-select-for-update-vs-serializable.md) | `SELECT … FOR UPDATE` ordenado em vez de `SERIALIZABLE` |
| [0004](docs/adr/0004-thin-api-sqlstate-mapping.md) | API fina: regras no banco, erros por SQLSTATE |

## Estrutura

```
db/migrations/   dbmate: schema versionado, cada arquivo com up e down
db/functions/    funções (CREATE OR REPLACE), aplicadas depois das migrações
db/tests/        pgTAP
db/seed/         carga histórica em massa (20 M postings)
bench/           pgbench, teste de concorrência, k6
api/             FastAPI + psycopg 3 (pool), testes pytest
docs/adr/        decisões de arquitetura
```
