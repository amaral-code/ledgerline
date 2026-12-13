-- migrate:up

-- Papéis:
--   ledger_owner  dono das tabelas e funções. NOLOGIN, sem SUPERUSER/BYPASSRLS.
--                 Como as tabelas têm FORCE RLS, até ele obedece às políticas.
--   app_rw        o que a aplicação pode fazer: SELECT (filtrado por RLS) e
--                 EXECUTE nas funções públicas. NENHUM INSERT/UPDATE/DELETE direto.
--   ledger_api    usuário de login da API; membro de app_rw. Senha definida fora
--                 da migração (make api-role), nunca commitada.
-- Papéis são globais no cluster: criação idempotente.
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'ledger_owner') THEN
        CREATE ROLE ledger_owner NOLOGIN NOSUPERUSER NOBYPASSRLS;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'app_rw') THEN
        CREATE ROLE app_rw NOLOGIN NOSUPERUSER NOBYPASSRLS;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'ledger_api') THEN
        CREATE ROLE ledger_api LOGIN NOSUPERUSER NOBYPASSRLS IN ROLE app_rw;
    END IF;
END $$;

ALTER SCHEMA ledger OWNER TO ledger_owner;
ALTER TABLE ledger.accounts         OWNER TO ledger_owner;
ALTER TABLE ledger.journal_entries  OWNER TO ledger_owner;
ALTER TABLE ledger.postings         OWNER TO ledger_owner;
ALTER TABLE ledger.account_balances OWNER TO ledger_owner;

-- Partições também (o dono do pai não "herda" as filhas)
DO $$
DECLARE
    p regclass;
BEGIN
    FOR p IN SELECT inhrelid::regclass FROM pg_inherits WHERE inhparent = 'ledger.postings'::regclass LOOP
        EXECUTE format('ALTER TABLE %s OWNER TO ledger_owner', p);
    END LOOP;
END $$;

-- Funções criadas pelas migrações anteriores (triggers, assert_entry_balanced...)
DO $$
DECLARE
    f regprocedure;
BEGIN
    FOR f IN SELECT p.oid::regprocedure FROM pg_proc p WHERE p.pronamespace = 'ledger'::regnamespace LOOP
        EXECUTE format('ALTER FUNCTION %s OWNER TO ledger_owner', f);
    END LOOP;
END $$;

REVOKE ALL ON ALL TABLES IN SCHEMA ledger FROM PUBLIC;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA ledger FROM PUBLIC;
ALTER DEFAULT PRIVILEGES FOR ROLE ledger_owner IN SCHEMA ledger REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;

GRANT USAGE ON SCHEMA ledger TO app_rw;
GRANT SELECT ON ledger.accounts, ledger.journal_entries, ledger.postings, ledger.account_balances TO app_rw;

-- migrate:down
REVOKE ALL ON ALL TABLES IN SCHEMA ledger FROM app_rw;
REVOKE USAGE ON SCHEMA ledger FROM app_rw;
ALTER DEFAULT PRIVILEGES FOR ROLE ledger_owner IN SCHEMA ledger GRANT EXECUTE ON FUNCTIONS TO PUBLIC;
REASSIGN OWNED BY ledger_owner TO CURRENT_USER;
DROP OWNED BY app_rw;
DROP OWNED BY ledger_owner;
DROP ROLE IF EXISTS ledger_api;
DROP ROLE IF EXISTS app_rw;
DROP ROLE IF EXISTS ledger_owner;
