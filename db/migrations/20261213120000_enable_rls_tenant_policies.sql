-- migrate:up

-- Isolamento multi-tenant com Row-Level Security.
-- O tenant vem de app.tenant_id (SET LOCAL pela API, por transação).
-- Sem app.tenant_id -> NULL -> nenhuma linha visível e nenhuma escrita aceita.
-- FORCE: a política vale até para o dono das tabelas (ledger_owner, Semana 3),
-- que é quem executa as funções SECURITY DEFINER.
DO $$
DECLARE
    t text;
BEGIN
    FOREACH t IN ARRAY ARRAY['accounts', 'journal_entries', 'postings', 'account_balances'] LOOP
        EXECUTE format('ALTER TABLE ledger.%I ENABLE ROW LEVEL SECURITY', t);
        EXECUTE format('ALTER TABLE ledger.%I FORCE ROW LEVEL SECURITY', t);
        EXECUTE format($p$
            CREATE POLICY tenant_isolation ON ledger.%I
                USING      (tenant_id = nullif(current_setting('app.tenant_id', true), '')::uuid)
                WITH CHECK (tenant_id = nullif(current_setting('app.tenant_id', true), '')::uuid)
        $p$, t);
    END LOOP;
END $$;

-- migrate:down
DO $$
DECLARE
    t text;
BEGIN
    FOREACH t IN ARRAY ARRAY['accounts', 'journal_entries', 'postings', 'account_balances'] LOOP
        EXECUTE format('DROP POLICY tenant_isolation ON ledger.%I', t);
        EXECUTE format('ALTER TABLE ledger.%I NO FORCE ROW LEVEL SECURITY', t);
        EXECUTE format('ALTER TABLE ledger.%I DISABLE ROW LEVEL SECURITY', t);
    END LOOP;
END $$;
