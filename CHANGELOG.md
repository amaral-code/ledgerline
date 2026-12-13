# Changelog

Formato: [Keep a Changelog](https://keepachangelog.com/pt-BR/1.1.0/). Versões: [SemVer](https://semver.org/lang/pt-BR/).

## [0.1.0] — 2026-12-13 · Fundação

### Adicionado
- Docker Compose com Postgres 16 + pgTAP e Makefile (`up`, `db`, `test`).
- Migrações dbmate: schema `ledger`, `accounts`, `journal_entries` e `postings` particionada por mês.
- Função `ensure_postings_partitions(from, to)`, idempotente.
- Testes pgTAP do schema (tipos, FKs compostas por tenant, CHECKs, partições).
- CI: migrações up → rollback de todas → up, e depois pgTAP.
- ADR 0001: dinheiro como `bigint` em centavos.
