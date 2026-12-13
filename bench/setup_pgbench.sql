-- Tenant fixo de benchmark com 1.000 carteiras bem fundeadas.
-- Idempotente: pode rodar várias vezes.
\set tenant '\'b0000000-0000-0000-0000-00000000be0c\''
BEGIN;
SELECT set_config('app.tenant_id', :tenant, true);
INSERT INTO ledger.accounts (tenant_id, code, name, kind, currency)
SELECT :tenant::uuid, 'bank', 'Banco', 'asset', 'BRL'
ON CONFLICT DO NOTHING;
INSERT INTO ledger.accounts (tenant_id, code, name, kind, currency)
SELECT :tenant::uuid, format('w:%s', g), format('Carteira %s', g), 'liability', 'BRL'
FROM generate_series(0, 999) g
ON CONFLICT DO NOTHING;
COMMIT;

-- Depósitos iniciais, um lançamento por carteira (pela função, como a API faria)
BEGIN;
SELECT set_config('app.tenant_id', :tenant, true);
SELECT count(ledger.post_entry(jsonb_build_object('postings', jsonb_build_array(
         jsonb_build_object('account', 'bank', 'amount', 1000000000),
         jsonb_build_object('account', a.code, 'amount', -1000000000)))))
FROM ledger.accounts a
WHERE a.tenant_id = :tenant::uuid AND a.code LIKE 'w:%'
  AND NOT EXISTS (SELECT 1 FROM ledger.postings p WHERE p.account_id = a.account_id);
COMMIT;
