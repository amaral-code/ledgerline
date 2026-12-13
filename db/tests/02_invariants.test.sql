-- Invariantes contábeis: nenhum caminho grava lançamento inválido.
BEGIN;
SELECT plan(17);

SET LOCAL app.tenant_id = '00000000-0000-0000-0000-0000000000a1';
INSERT INTO ledger.accounts (tenant_id, code, name, kind, currency, allow_negative) VALUES
    (ledger.current_tenant(), 'bank',       'Banco',          'asset',     'BRL', false),
    (ledger.current_tenant(), 'wallet:ana', 'Carteira Ana',   'liability', 'BRL', false),
    (ledger.current_tenant(), 'wallet:bia', 'Carteira Bia',   'liability', 'BRL', false),
    (ledger.current_tenant(), 'overdraft',  'Cheque especial','liability', 'BRL', true),
    (ledger.current_tenant(), 'bank:usd',   'Banco USD',      'asset',     'USD', false);

-- ---------------------------------------------------------------- caminho feliz
SELECT lives_ok(
    $$SELECT ledger.post_entry('{"description":"depósito","postings":[{"account":"bank","amount":1000},{"account":"wallet:ana","amount":-1000}]}')$$,
    'lançamento balanceado é aceito');
SELECT is((SELECT balance FROM ledger.account_balances JOIN ledger.accounts USING (account_id) WHERE code = 'wallet:ana' AND accounts.tenant_id = ledger.current_tenant()),
          -1000::bigint, 'saldo bruto da carteira = -1000 (crédito)');

-- ---------------------------------------------------------------- via post_entry
SELECT throws_ok(
    $$SELECT ledger.post_entry('{"postings":[{"account":"bank","amount":1000},{"account":"wallet:ana","amount":-999}]}')$$,
    '23514', NULL, 'post_entry rejeita lançamento desbalanceado');
SELECT throws_ok(
    $$SELECT ledger.post_entry('{"postings":[{"account":"bank","amount":10},{"account":"bank:usd","amount":-10}]}')$$,
    '23514', 'all postings of an entry must share one currency', 'post_entry rejeita moedas misturadas');
SELECT throws_ok(
    $$SELECT ledger.post_entry('{"postings":[{"account":"bank","amount":10}]}')$$,
    '22023', NULL, 'post_entry exige 2+ linhas');
SELECT throws_ok(
    $$SELECT ledger.post_entry('{"postings":[{"account":"bank","amount":10.5},{"account":"wallet:ana","amount":-10.5}]}')$$,
    '22023', NULL, 'amount precisa ser inteiro (centavos)');
SELECT throws_ok(
    $$SELECT ledger.post_entry('{"postings":[{"account":"bank","amount":10},{"account":"nao-existe","amount":-10}]}')$$,
    'P0002', NULL, 'conta inexistente');
SELECT throws_ok(
    $$SELECT ledger.post_entry('{"postings":[{"account":"bank","amount":10},{"account":"bank","amount":-10}]}')$$,
    '22023', NULL, 'mesma conta duas vezes no lançamento');

-- ---------------------------------------------------------------- saldo negativo
SELECT throws_ok(
    $$SELECT ledger.post_entry('{"postings":[{"account":"wallet:ana","amount":1500},{"account":"wallet:bia","amount":-1500}]}')$$,
    '23514', NULL, 'transferência acima do saldo é barrada pelo CHECK');
SELECT lives_ok(
    $$SELECT ledger.post_entry('{"postings":[{"account":"overdraft","amount":5000},{"account":"wallet:bia","amount":-5000}]}')$$,
    'conta com allow_negative pode ficar negativa');

-- ---------------------------------------------------------------- sem passar pela função
-- O constraint trigger roda no COMMIT; SET CONSTRAINTS ... IMMEDIATE antecipa a checagem.
SELECT throws_ok($$
    WITH e AS (INSERT INTO ledger.journal_entries (tenant_id) VALUES (ledger.current_tenant()) RETURNING entry_id)
    INSERT INTO ledger.postings (entry_id, tenant_id, account_id, amount, posted_at)
    SELECT e.entry_id, ledger.current_tenant(), a.account_id, 777, now()
      FROM e, ledger.accounts a WHERE a.code = 'bank' AND a.tenant_id = ledger.current_tenant();
    SET CONSTRAINTS ALL IMMEDIATE$$,
    '23514', NULL, 'INSERT direto desbalanceado é barrado pelo constraint trigger');

-- ---------------------------------------------------------------- append-only
SELECT throws_ok($$UPDATE ledger.postings SET amount = amount * 2$$,
                 '55000', NULL, 'UPDATE em postings é proibido');
SELECT throws_ok($$DELETE FROM ledger.journal_entries$$,
                 '55000', NULL, 'DELETE em journal_entries é proibido');

-- ---------------------------------------------------------------- estorno
SELECT ledger.post_entry('{"description":"compra","postings":[{"account":"wallet:ana","amount":300},{"account":"bank","amount":-300}]}') AS compra \gset
SELECT lives_ok(format($$SELECT ledger.reverse_entry(%L)$$, :'compra'), 'estorno é aceito');
SELECT is((SELECT sum(amount) FROM ledger.postings p
            JOIN ledger.journal_entries e USING (entry_id)
           WHERE p.entry_id = :'compra'::uuid OR e.reverses = :'compra'::uuid),
          0::numeric, 'original + estorno se anulam');
SELECT throws_ok(format($$SELECT ledger.reverse_entry(%L)$$, :'compra'),
                 '23505', NULL, 'não estorna duas vezes');

-- ---------------------------------------------------------------- saldo = soma das linhas
SELECT is_empty($$
    SELECT b.account_id FROM ledger.account_balances b
    LEFT JOIN (SELECT account_id, sum(amount) s FROM ledger.postings GROUP BY 1) p USING (account_id)
    WHERE b.balance <> coalesce(p.s, 0)$$,
    'account_balances bate com a soma de postings');

SELECT * FROM finish();
ROLLBACK;
