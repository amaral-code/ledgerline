BEGIN;
SELECT plan(19);

SELECT has_schema('ledger');
SELECT has_table('ledger', 'accounts', 'accounts existe');
SELECT has_table('ledger', 'journal_entries', 'journal_entries existe');
SELECT has_table('ledger', 'postings', 'postings existe');

-- Dinheiro é bigint em unidades mínimas: nada de float/numeric sem escala
SELECT col_type_is('ledger', 'postings', 'amount', 'bigint', 'amount é bigint (centavos)');
SELECT col_type_is('ledger', 'accounts', 'currency', 'character(3)', 'moeda ISO-4217 em char(3)');
SELECT col_not_null('ledger', 'postings', 'amount', 'amount é obrigatório');
SELECT col_not_null('ledger', 'postings', 'posted_at', 'posted_at é obrigatório (chave de partição)');

SELECT is((SELECT relkind::text FROM pg_class WHERE oid = 'ledger.postings'::regclass), 'p',
          'postings é particionada');
SELECT is((SELECT partstrat::text FROM pg_partitioned_table WHERE partrelid = 'ledger.postings'::regclass), 'r',
          'particionamento por RANGE');

SELECT col_is_pk('ledger', 'accounts', 'account_id', 'account_id é a PK');
SELECT col_is_unique('ledger', 'accounts', ARRAY['tenant_id', 'code'], 'código único por tenant');
SELECT fk_ok('ledger', 'postings', ARRAY['tenant_id', 'account_id'],
             'ledger', 'accounts', ARRAY['tenant_id', 'account_id']);
SELECT fk_ok('ledger', 'postings', ARRAY['tenant_id', 'entry_id'],
             'ledger', 'journal_entries', ARRAY['tenant_id', 'entry_id']);

-- CHECKs
SELECT throws_ok($$INSERT INTO ledger.accounts (tenant_id, code, name, kind, currency)
                   VALUES (gen_random_uuid(), 'x', 'x', 'banana', 'BRL')$$,
                 '23514', NULL, 'kind fora do domínio é rejeitado');
SELECT throws_ok($$INSERT INTO ledger.accounts (tenant_id, code, name, kind, currency)
                   VALUES (gen_random_uuid(), 'x', 'x', 'asset', 'brl')$$,
                 '23514', NULL, 'moeda precisa ser maiúscula ISO');

INSERT INTO ledger.accounts (tenant_id, code, name, kind, currency)
VALUES ('00000000-0000-0000-0000-00000000000a', 'wallet', 'Carteira', 'liability', 'BRL'),
       ('00000000-0000-0000-0000-00000000000a', 'cash',   'Caixa',    'asset',     'BRL');
SELECT is((SELECT normal_sign FROM ledger.accounts WHERE code = 'wallet' AND tenant_id = '00000000-0000-0000-0000-00000000000a'), -1::smallint,
          'passivo tem sinal natural -1 (cresce com crédito)');

-- Partição do mês corrente e do próximo existem
SELECT isnt(to_regclass(format('ledger.postings_%s', to_char(now(), 'YYYY_MM'))), NULL,
            'partição do mês corrente existe');
SELECT isnt(to_regclass(format('ledger.postings_%s', to_char(now() + interval '1 month', 'YYYY_MM'))), NULL,
            'partição do próximo mês existe');

SELECT * FROM finish();
ROLLBACK;
