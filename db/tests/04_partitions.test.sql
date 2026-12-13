-- Falha se faltar a partição do próximo mês (o INSERT do dia 1º quebraria).
BEGIN;
SELECT plan(5);

SELECT ok((SELECT months_ahead FROM ledger.postings_partition_health) >= 1,
          'há pelo menos 1 mês de partição à frente');
SELECT isnt(to_regclass(format('ledger.postings_%s', to_char(now() + interval '1 month', 'YYYY_MM'))), NULL,
            'partição do próximo mês existe');
SELECT is(ledger.maintain_postings_partitions(3), 0, 'manutenção é idempotente (2ª execução não cria nada)');
SELECT is((SELECT count(*)::int FROM pg_inherits i JOIN pg_class c ON c.oid = i.inhrelid
            WHERE i.inhparent = 'ledger.postings'::regclass
              AND c.relowner <> 'ledger_owner'::regrole), 0,
          'todas as partições pertencem ao ledger_owner');
SELECT hasnt_table('ledger', 'postings_default', 'sem partição DEFAULT (mês faltando falha alto)');

SELECT * FROM finish();
ROLLBACK;
