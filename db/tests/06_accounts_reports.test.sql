-- open_account (idempotente) e relatórios: balancete, razão e conciliação.
BEGIN;
SELECT plan(9);

SET LOCAL app.tenant_id = '00000000-0000-0000-0000-0000000000c6';
SET LOCAL ROLE app_rw;

SELECT ledger.open_account('bank', 'Banco', 'asset', 'BRL', true);
SELECT ledger.open_account('w:a', 'Carteira A', 'liability', 'BRL');
SELECT ledger.open_account('w:b', 'Carteira B', 'liability', 'BRL');
SELECT ledger.open_account('fees', 'Tarifas', 'revenue', 'BRL');

SELECT is(ledger.open_account('w:a', 'Carteira A', 'liability', 'BRL'),
          (SELECT account_id FROM ledger.accounts WHERE code = 'w:a'),
          'open_account é idempotente: mesmo code + mesmos atributos devolve a conta existente');
SELECT throws_ok($$SELECT ledger.open_account('w:a', 'Outro nome', 'liability', 'BRL')$$, '23505', NULL,
                 'mesmo code com atributos diferentes é conflito');
SELECT throws_ok($$INSERT INTO ledger.accounts (tenant_id, code, name, kind, currency)
                   VALUES (ledger.current_tenant(), 'x', 'x', 'asset', 'BRL')$$, '42501', NULL,
                 'app_rw não insere em accounts direto');

SELECT ledger.post_entry('{"postings":[{"account":"bank","amount":1000},{"account":"w:a","amount":-1000}]}');
SELECT ledger.post_entry('{"postings":[{"account":"bank","amount":500},{"account":"w:b","amount":-500}]}');
SELECT ledger.post_entry('{"postings":[{"account":"w:a","amount":30},{"account":"fees","amount":-30}]}');

SELECT is((SELECT sum(debit) FROM ledger.trial_balance()), (SELECT sum(credit) FROM ledger.trial_balance()),
          'balancete: débitos = créditos');
SELECT results_eq(
    $$SELECT code, debit, credit FROM ledger.trial_balance() ORDER BY code$$,
    $$VALUES ('bank'::text, 1500::bigint, 0::bigint), ('fees', 0, 30), ('w:a', 0, 970), ('w:b', 0, 500)$$,
    'balancete por conta');
SELECT is((SELECT sum(debit) FROM ledger.trial_balance(now() - interval '1 day')), NULL::numeric,
          'balancete no passado (antes de tudo) é vazio');

-- os dois lançamentos têm o mesmo posted_at (mesma transação): o último da ordem da janela fecha em 970
SELECT is((SELECT running_balance FROM ledger.account_statement(
               (SELECT account_id FROM ledger.accounts WHERE code = 'w:a'), now() - interval '1 hour')
            ORDER BY posted_at DESC, entry_id DESC LIMIT 1),
          970::bigint, 'razão: saldo corrente acumulado por janela fecha no saldo da conta');

SELECT is_empty('SELECT * FROM ledger.reconcile_balances()', 'conciliação sem divergências');

RESET ROLE;
-- outro tenant não enxerga nada do balancete deste
SET LOCAL app.tenant_id = '00000000-0000-0000-0000-0000000000c7';
SET LOCAL ROLE app_rw;
SELECT is_empty('SELECT * FROM ledger.trial_balance()', 'balancete isolado por tenant');

SELECT * FROM finish();
ROLLBACK;
