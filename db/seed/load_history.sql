-- Gera histórico sintético em volume para benchmark (padrão: 10 M lançamentos = 20 M postings),
-- espalhado pelos últimos 12 meses, no tenant de benchmark (bench/setup_pgbench.sql antes).
--
-- Uso: psql "$DATABASE_URL" -v entries=10000000 -f db/seed/load_history.sql
--
-- Carga em massa NÃO passa por post_entry: com session_replication_role = replica os
-- triggers (saldo, checagem deferida) e as FKs ficam desligados nesta sessão. Por isso:
--   * os dados são gerados já balanceados (2 linhas, +x e -x) e com FKs válidas;
--   * no final account_balances é recalculado e os snapshots diários são gerados;
--   * o script confere as invariantes em SQL antes de terminar.
-- Exige superusuário. Nunca use isso como caminho de escrita da aplicação.
\if :{?entries}
\else
  \set entries 10000000
\endif
\set tenant '\'b0000000-0000-0000-0000-00000000be0c\''
\timing on

SET session_replication_role = replica;
SET maintenance_work_mem = '512MB';

SELECT ledger.ensure_postings_partitions((now() - interval '13 months')::date, now()::date);

CREATE TEMP TABLE wallets AS
SELECT row_number() OVER (ORDER BY code) - 1 AS n, account_id
FROM ledger.accounts WHERE tenant_id = :tenant::uuid AND code LIKE 'w:%';
CREATE INDEX ON wallets (n);
SELECT count(*) AS wallets FROM wallets \gset


CREATE TEMP TABLE gen AS
SELECT g,
       gen_random_uuid() AS entry_id,
       now() - interval '365 days' + (g::double precision / :entries) * interval '365 days' - interval '1 hour' AS t,
       (random() * (:wallets - 1))::int AS src,
       1 + (random() * 499)::int AS amount
FROM generate_series(1, :entries) g;

INSERT INTO ledger.journal_entries (entry_id, tenant_id, posted_at, description)
SELECT entry_id, :tenant::uuid, t, 'carga sintética' FROM gen;

INSERT INTO ledger.postings (entry_id, tenant_id, account_id, amount, posted_at)
SELECT gen.entry_id, :tenant::uuid, w.account_id, v.sinal * gen.amount, gen.t
FROM gen
CROSS JOIN LATERAL (VALUES (1, gen.src), (-1, (gen.src + 1 + gen.g % (:wallets - 1)) % :wallets)) v(sinal, n)
JOIN wallets w ON w.n = v.n;

DROP TABLE gen;
RESET session_replication_role;

-- Saldo corrente = soma de tudo
UPDATE ledger.account_balances b
SET balance = s.total, version = version + s.n, updated_at = now()
FROM (SELECT account_id, sum(amount) AS total, count(*) AS n FROM ledger.postings
      WHERE tenant_id = :tenant::uuid GROUP BY account_id) s
WHERE b.account_id = s.account_id;

VACUUM (ANALYZE) ledger.postings;
VACUUM (ANALYZE) ledger.journal_entries;

-- Snapshots diários do último ano (incrementais).
-- A carga grava no PASSADO: qualquer snapshot do tenant tirado antes (ou durante) dela
-- ficou desatualizado e o ON CONFLICT DO NOTHING o manteria. Invalida e refaz.
-- (achado pelo ledger.reconcile_balances(): 1.000 carteiras com snapshot de D-1 = 0)
DELETE FROM ledger.balance_snapshots WHERE tenant_id = :tenant::uuid;
SELECT sum(ledger.take_balance_snapshots(d)) AS snapshots
FROM generate_series(date_trunc('day', now()) - interval '365 days', date_trunc('day', now()) - interval '1 day', interval '1 day') d;

-- Conferências
SELECT (SELECT coalesce(sum(amount), 0) FROM ledger.postings WHERE tenant_id = :tenant::uuid) = 0 AS soma_global_zero,
       (SELECT count(*) FROM ledger.postings) AS total_postings,
       pg_size_pretty((SELECT sum(pg_total_relation_size(inhrelid)) FROM pg_inherits
                        WHERE inhparent = 'ledger.postings'::regclass)) AS tamanho_postings;
