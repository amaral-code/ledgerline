# Changelog

Formato: [Keep a Changelog](https://keepachangelog.com/pt-BR/1.1.0/). Versões: [SemVer](https://semver.org/lang/pt-BR/).

## [1.0.0] — 2026-12-13 · API e carga

### Adicionado
- `open_account` (idempotente por `code`): a aplicação não insere contas direto na tabela.
- Relatórios em SQL: `trial_balance(at)`, `account_statement(account, from, to)` com saldo corrente
  (`sum() OVER`) e `reconcile_balances()` (saldo e snapshot vs soma dos postings).
- API FastAPI + psycopg 3 com pool: `POST /accounts`, `POST /entries` (`Idempotency-Key`),
  `POST /entries/{id}/reverse`, `GET /accounts/{id}/balance?at=`, `GET /accounts/{id}/statement`,
  `GET /reports/trial-balance`, `GET /reports/reconciliation`.
- Mapeamento SQLSTATE → HTTP (23514→422, LG409→409, 23505→409, P0002→404, 22023→400, 42501→403).
- 14 testes de integração (pytest) e 9 casos pgTAP novos (76 no total), ambos no CI, com `ruff`.
- Cenário k6 com thresholds de p99: 300 req/s, 0 falhas, p99 16,9 ms.
- ADR 0004: API fina, regras no banco.

### Corrigido
- A carga retroativa mantinha snapshots tirados durante a carga (achado pela conciliação).
- Testes pgTAP que liam como superusuário passaram a filtrar pelo tenant do teste.

## [0.4.0] — 2026-12-13 · Escala

### Adicionado
- Manutenção de partições (`maintain_postings_partitions`, view `postings_partition_health`) e `make maintain`.
- `balance_snapshots` + `balance_at(account, ts)`: snapshot diário + delta.
- Índice covering `(account_id, posted_at) INCLUDE (amount)` por partição.
- `postings.posted_at` herdado do lançamento (FK composta): a checagem de balanceamento poda partições.
- Papel `ledger_checker` (BYPASSRLS, NOLOGIN) dono das funções de trigger.
- `run_in_tx` com retry de `40001`/`40P01`, teste de concorrência e cenários pgbench.
- Carga histórica de 20 M postings (`db/seed/load_history.sql`).
- ADR 0003: `SELECT … FOR UPDATE` ordenado em vez de `SERIALIZABLE`.

### Corrigido
- Checagem deferida falhava no `COMMIT` com `permission denied` quando a transação rodava como `app_rw` (achado pelo teste de concorrência).

### Desempenho
- `post_entry`: 1.700 tps (p99 19 ms); `balance_at`: p99 2,35 ms com 20 M postings.

## [0.3.0] — 2026-12-13 · Multi-tenant e idempotência

### Adicionado
- Row-Level Security (habilitado e forçado) em todas as tabelas, com o tenant vindo de `SET LOCAL app.tenant_id`.
- Papéis `ledger_owner` (dono, sem BYPASSRLS), `app_rw` (só SELECT e EXECUTE) e `ledger_api` (login).
- `post_entry` e `reverse_entry` como `SECURITY DEFINER` com `search_path` fixo.
- `idempotency_keys`: mesma chave e mesmo payload devolvem o mesmo lançamento; payload diferente dá erro `LG409`.
- Testes pgTAP rodando como `app_rw` (16 casos).
- ADR 0002: RLS em vez de schema por tenant.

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
