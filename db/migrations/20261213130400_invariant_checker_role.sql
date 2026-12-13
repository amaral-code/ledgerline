-- migrate:up

-- Correção: o constraint trigger DEFERIDO roda no COMMIT, com o papel de quem
-- commita (app_rw), fora do SECURITY DEFINER de post_entry. Resultado: "permission
-- denied for function assert_entry_balanced". Achado pelo bench/concurrency_test.py
-- (os testes pgTAP terminavam em ROLLBACK e nunca disparavam a checagem).
--
-- Além disso, a checagem PRECISA enxergar todas as linhas do lançamento,
-- independentemente de RLS/tenant da sessão (ex.: carga feita por job sem tenant).
--
-- Solução: papel dedicado ledger_checker (NOLOGIN, BYPASSRLS, só SELECT) dono
-- da função de checagem. Os triggers viram SECURITY DEFINER (ledger_owner) e
-- chamam a checagem, que roda como ledger_checker.
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'ledger_checker') THEN
        CREATE ROLE ledger_checker NOLOGIN NOSUPERUSER BYPASSRLS;
    END IF;
END $$;
COMMENT ON ROLE ledger_checker IS 'Só lê: executa as checagens de invariante sem filtro de RLS';

GRANT USAGE ON SCHEMA ledger TO ledger_checker;
GRANT SELECT ON ledger.postings, ledger.accounts TO ledger_checker;

ALTER FUNCTION ledger.assert_entry_balanced(uuid, timestamptz) OWNER TO ledger_checker;
ALTER FUNCTION ledger.assert_entry_balanced(uuid, timestamptz)
    SECURITY DEFINER SET search_path = pg_catalog, ledger, pg_temp;
REVOKE ALL ON FUNCTION ledger.assert_entry_balanced(uuid, timestamptz) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION ledger.assert_entry_balanced(uuid, timestamptz) TO ledger_owner;

ALTER FUNCTION ledger.trg_postings_balanced()
    SECURITY DEFINER SET search_path = pg_catalog, ledger, pg_temp;
ALTER FUNCTION ledger.trg_entry_has_postings()
    SECURITY DEFINER SET search_path = pg_catalog, ledger, pg_temp;

-- migrate:down
ALTER FUNCTION ledger.trg_entry_has_postings() SECURITY INVOKER RESET search_path;
ALTER FUNCTION ledger.trg_postings_balanced() SECURITY INVOKER RESET search_path;
ALTER FUNCTION ledger.assert_entry_balanced(uuid, timestamptz) SECURITY INVOKER RESET search_path;
ALTER FUNCTION ledger.assert_entry_balanced(uuid, timestamptz) OWNER TO ledger_owner;
REVOKE ALL ON ledger.postings, ledger.accounts FROM ledger_checker;
REVOKE USAGE ON SCHEMA ledger FROM ledger_checker;
DROP ROLE ledger_checker;
