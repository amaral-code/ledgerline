# Ledgerline

**Ledger de partidas dobradas em PostgreSQL: as invariantes são garantidas pelo banco.**

Um ledger é o coração de qualquer fintech: contas, lançamentos e saldos que nunca podem ficar errados.
Aqui **o próprio PostgreSQL** garante que:

- todo lançamento soma zero (validado no `COMMIT`);
- contas marcadas como "sem saldo negativo" nunca ficam negativas, mesmo sob concorrência;
- a mesma requisição nunca é lançada duas vezes (idempotência);
- um tenant nunca enxerga os dados de outro (Row-Level Security);
- nada é apagado ou editado: correção só por estorno.

A API é fina de propósito. Toda regra crítica mora em SQL e é provada com testes pgTAP.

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

## Rodando

```bash
make up      # Postgres 16 + pgTAP via docker compose
make db      # migrações (dbmate) + funções
make test    # testes pgTAP
```

Requisitos: Docker, [dbmate](https://github.com/amacneil/dbmate) e `pg_prove` (pacote `libtap-parser-sourcehandler-pgtap-perl`).

## Decisões (ADRs)

| # | Decisão |
|---|---------|
| [0001](docs/adr/0001-store-money-as-bigint-minor-units.md) | Dinheiro como `bigint` em unidades mínimas |

## Estrutura

```
db/migrations/   dbmate: schema versionado, cada arquivo com up e down
db/functions/    funções (CREATE OR REPLACE), aplicadas depois das migrações
db/tests/        pgTAP
docs/adr/        decisões de arquitetura
```
