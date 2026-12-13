-- Isolamento multi-tenant (RLS) e idempotência, testados com o papel da aplicação.
BEGIN;
SELECT plan(18);

-- Superusuário prepara dois tenants (superusuário ignora RLS)
INSERT INTO ledger.accounts (tenant_id, code, name, kind, currency) VALUES
    ('00000000-0000-0000-0000-0000000000a1', 'bank', 'Banco A',    'asset',     'BRL'),
    ('00000000-0000-0000-0000-0000000000a1', 'w',    'Carteira A', 'liability', 'BRL'),
    ('00000000-0000-0000-0000-0000000000b2', 'bank', 'Banco B',    'asset',     'BRL'),
    ('00000000-0000-0000-0000-0000000000b2', 'w',    'Carteira B', 'liability', 'BRL');

-- ---------------------------------------------------------------- papéis
SELECT is((SELECT rolbypassrls OR rolsuper FROM pg_roles WHERE rolname = 'app_rw'), false,
          'app_rw não é superusuário nem BYPASSRLS');
SELECT is((SELECT rolbypassrls OR rolsuper FROM pg_roles WHERE rolname = 'ledger_owner'), false,
          'ledger_owner não é superusuário nem BYPASSRLS');
SELECT ok(NOT has_table_privilege('app_rw', 'ledger.postings', 'INSERT'), 'app_rw não tem INSERT em postings');
SELECT ok(NOT has_table_privilege('app_rw', 'ledger.journal_entries', 'INSERT'), 'app_rw não tem INSERT em journal_entries');
SELECT ok(NOT has_table_privilege('app_rw', 'ledger.account_balances', 'UPDATE'), 'app_rw não tem UPDATE em account_balances');
SELECT ok(has_function_privilege('app_rw', 'ledger.post_entry(jsonb, text)', 'EXECUTE'), 'app_rw executa post_entry');
SELECT ok(NOT has_function_privilege('app_rw', 'ledger.ensure_postings_partitions(date, date)', 'EXECUTE'),
          'app_rw não executa funções de manutenção');
SELECT is((SELECT count(*)::int FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
            WHERE n.nspname = 'ledger' AND c.relkind IN ('r', 'p') AND c.relispartition = false
              AND NOT (c.relrowsecurity AND c.relforcerowsecurity)), 0,
          'toda tabela do ledger tem RLS habilitado e forçado');

-- ---------------------------------------------------------------- como a aplicação
SET LOCAL ROLE app_rw;
SET LOCAL app.tenant_id = '00000000-0000-0000-0000-0000000000a1';

SELECT ledger.post_entry('{"postings":[{"account":"bank","amount":500},{"account":"w","amount":-500}]}', 'pix-001') AS e1 \gset

SELECT is((SELECT count(*)::int FROM ledger.accounts), 2, 'tenant A vê só as 2 contas dele');
-- Regressão: a checagem deferida roda no COMMIT com o papel da aplicação
SELECT lives_ok($$SET CONSTRAINTS ALL IMMEDIATE$$, 'checagem deferida passa quando quem commita é app_rw');
SET CONSTRAINTS ALL DEFERRED;
SELECT throws_ok($$INSERT INTO ledger.postings (entry_id, tenant_id, account_id, amount, posted_at)
                   VALUES (gen_random_uuid(), ledger.current_tenant(), gen_random_uuid(), 1, now())$$,
                 '42501', NULL, 'INSERT direto em postings é negado à aplicação');

-- idempotência
SELECT is(ledger.post_entry('{ "postings": [{"amount":500,"account":"bank"}, {"account":"w","amount":-500}] }', 'pix-001'),
          :'e1'::uuid, 'mesma chave + mesmo payload (outra formatação) devolve o mesmo lançamento');
SELECT is((SELECT count(*)::int FROM ledger.journal_entries), 1, 'o replay não gravou nada novo');
SELECT throws_ok($$SELECT ledger.post_entry('{"postings":[{"account":"bank","amount":999},{"account":"w","amount":-999}]}', 'pix-001')$$,
                 'LG409', NULL, 'mesma chave + payload diferente = conflito (409)');

-- ---------------------------------------------------------------- tenant B
SET LOCAL app.tenant_id = '00000000-0000-0000-0000-0000000000b2';
SELECT is((SELECT count(*)::int FROM ledger.postings), 0, 'tenant B não lê os postings do tenant A');
SELECT throws_ok(format($$SELECT ledger.reverse_entry(%L)$$, :'e1'),
                 'P0002', NULL, 'tenant B não estorna lançamento do tenant A');
SELECT lives_ok($$SELECT ledger.post_entry('{"postings":[{"account":"bank","amount":10},{"account":"w","amount":-10}]}', 'pix-001')$$,
                'a mesma chave em outro tenant é independente');

-- Job sem tenant (superusuário): a checagem enxerga as linhas mesmo assim
RESET ROLE;
RESET app.tenant_id;
SELECT lives_ok($$
    WITH e AS (INSERT INTO ledger.journal_entries (tenant_id, posted_at)
               VALUES ('00000000-0000-0000-0000-0000000000b2', now()) RETURNING entry_id, posted_at)
    INSERT INTO ledger.postings (entry_id, tenant_id, account_id, amount, posted_at)
    SELECT e.entry_id, a.tenant_id, a.account_id, CASE a.code WHEN 'bank' THEN 5 ELSE -5 END, e.posted_at
      FROM e, ledger.accounts a WHERE a.tenant_id = '00000000-0000-0000-0000-0000000000b2';
    SET CONSTRAINTS ALL IMMEDIATE$$,
    'carga sem tenant definido: checagem vê todas as linhas (ledger_checker ignora RLS)');

SELECT * FROM finish();
ROLLBACK;
