# Changelog

Formato: [Keep a Changelog](https://keepachangelog.com/pt-BR/1.1.0/). Versões: [SemVer](https://semver.org/lang/pt-BR/).

## [0.2.0] — 2026-12-13 · Invariantes

### Adicionado
- `CONSTRAINT TRIGGER ... DEFERRABLE INITIALLY DEFERRED`: todo lançamento tem 2+ linhas, uma moeda e soma zero, conferido no `COMMIT` por qualquer caminho.
- `account_balances`: saldo corrente mantido por trigger, com `CHECK` que barra saldo negativo em contas restritas.
- `post_entry(payload jsonb)`: valida o payload, resolve contas por código ou uuid e trava os saldos em ordem de `account_id` (sem deadlock).
- `reverse_entry(entry_id)`: estorno espelho, uma vez só, sem estornar estorno.
- Guarda append-only: `UPDATE`/`DELETE`/`TRUNCATE` proibidos em `postings` e `journal_entries`.
- Testes pgTAP das invariantes (17 casos).

## [0.1.0] — 2026-12-13 · Fundação

### Adicionado
- Docker Compose com Postgres 16 + pgTAP e Makefile (`up`, `db`, `test`).
- Migrações dbmate: schema `ledger`, `accounts`, `journal_entries` e `postings` particionada por mês.
- Função `ensure_postings_partitions(from, to)`, idempotente.
- Testes pgTAP do schema (tipos, FKs compostas por tenant, CHECKs, partições).
- CI: migrações up → rollback de todas → up, e depois pgTAP.
- ADR 0001: dinheiro como `bigint` em centavos.
