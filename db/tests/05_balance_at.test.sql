-- balance_at (snapshot + delta) tem de bater com a soma ingênua de todo o histórico.
BEGIN;
SELECT plan(7);

INSERT INTO ledger.accounts (account_id, tenant_id, code, name, kind, currency) VALUES
    ('aaaaaaaa-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000000a1', 'bank', 'Banco',    'asset',     'BRL'),
    ('aaaaaaaa-0000-0000-0000-000000000002', '00000000-0000-0000-0000-0000000000a1', 'w',    'Carteira', 'liability', 'BRL');

-- Histórico: 1 depósito de 100 a cada 6 horas nos últimos 10 dias (superusuário grava no passado)
WITH ts AS (
    SELECT g AS t, gen_random_uuid() AS e
    FROM generate_series(now() - interval '10 days', now() - interval '1 hour', interval '6 hours') g
), je AS (
    INSERT INTO ledger.journal_entries (entry_id, tenant_id, posted_at)
    SELECT e, '00000000-0000-0000-0000-0000000000a1', t FROM ts
)
INSERT INTO ledger.postings (entry_id, tenant_id, account_id, amount, posted_at)
SELECT e, '00000000-0000-0000-0000-0000000000a1', acc, amt, t
FROM ts, (VALUES ('aaaaaaaa-0000-0000-0000-000000000001'::uuid, 100),
                 ('aaaaaaaa-0000-0000-0000-000000000002'::uuid, -100)) v(acc, amt);

-- Snapshots diários dos últimos 9 dias
SELECT ledger.take_balance_snapshots(d)
FROM generate_series(date_trunc('day', now()) - interval '8 days', date_trunc('day', now()) - interval '1 day', interval '1 day') d;

SELECT is((SELECT count(DISTINCT as_of)::int FROM ledger.balance_snapshots WHERE tenant_id = '00000000-0000-0000-0000-0000000000a1'), 8, '8 snapshots diários gravados');
SELECT throws_ok($$SELECT ledger.take_balance_snapshots(now())$$, '22023', NULL,
                 'snapshot "agora" é recusado (transações em voo)');

SET LOCAL app.tenant_id = '00000000-0000-0000-0000-0000000000a1';
SET LOCAL ROLE app_rw;

-- Compara com a soma ingênua em vários instantes (antes, entre e depois dos snapshots)
SELECT is_empty($$
    SELECT t FROM generate_series(now() - interval '11 days', now(), interval '7 hours 13 minutes') t
    WHERE ledger.balance_at('aaaaaaaa-0000-0000-0000-000000000002', t)
       <> coalesce((SELECT -sum(amount) FROM ledger.postings
                     WHERE account_id = 'aaaaaaaa-0000-0000-0000-000000000002' AND posted_at <= t), 0)
$$, 'balance_at = soma ingênua em 37 instantes diferentes');

SELECT is(ledger.balance_at('aaaaaaaa-0000-0000-0000-000000000002', now() - interval '20 days'), 0::bigint,
          'antes do primeiro lançamento o saldo é 0');
SELECT is(ledger.balance_at('aaaaaaaa-0000-0000-0000-000000000001'),
          (SELECT balance FROM ledger.account_balances WHERE account_id = 'aaaaaaaa-0000-0000-0000-000000000001'),
          'balance_at(agora) = saldo corrente de account_balances');
SELECT ok(ledger.balance_at('aaaaaaaa-0000-0000-0000-000000000002') > 0,
          'saldo natural do passivo é positivo (crédito)');

SET LOCAL app.tenant_id = '00000000-0000-0000-0000-0000000000b2';
SELECT throws_ok($$SELECT ledger.balance_at('aaaaaaaa-0000-0000-0000-000000000001')$$, 'P0002', NULL,
                 'outro tenant não consulta o saldo');

SELECT * FROM finish();
ROLLBACK;
