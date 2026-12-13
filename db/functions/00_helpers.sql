-- Tenant da sessão, definido pela API com SET LOCAL app.tenant_id = '<uuid>'.
-- Falha alto se não estiver definido: nunca "adivinha" tenant.
CREATE OR REPLACE FUNCTION ledger.current_tenant()
RETURNS uuid
LANGUAGE plpgsql STABLE
AS $$
DECLARE
    v text := current_setting('app.tenant_id', true);
BEGIN
    IF v IS NULL OR v = '' THEN
        RAISE EXCEPTION 'app.tenant_id is not set for this transaction'
            USING ERRCODE = '42501', HINT = 'SET LOCAL app.tenant_id = ''<uuid>''';
    END IF;
    RETURN v::uuid;
END $$;

COMMENT ON FUNCTION ledger.current_tenant() IS 'uuid do tenant em app.tenant_id; erro 42501 se ausente';

ALTER FUNCTION ledger.current_tenant() OWNER TO ledger_owner;
REVOKE ALL ON FUNCTION ledger.current_tenant() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION ledger.current_tenant() TO app_rw;
