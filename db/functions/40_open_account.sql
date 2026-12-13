-- ledger.open_account: abre uma conta no tenant da sessão.
-- A aplicação não tem INSERT em accounts; esta função valida e grava como
-- ledger_owner (RLS continua valendo: tenant_id vem de current_tenant()).
-- Idempotente por (tenant, code): reabrir com os mesmos atributos devolve o
-- account_id existente; com atributos diferentes é conflito (23505).
CREATE OR REPLACE FUNCTION ledger.open_account(
    p_code           text,
    p_name           text,
    p_kind           text,
    p_currency       text,
    p_allow_negative boolean DEFAULT false
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, ledger, pg_temp
AS $$
DECLARE
    v_tenant uuid := ledger.current_tenant();
    v_acc    ledger.accounts;
BEGIN
    INSERT INTO ledger.accounts (tenant_id, code, name, kind, currency, allow_negative)
    VALUES (v_tenant, p_code, p_name, p_kind, p_currency, p_allow_negative)
    ON CONFLICT (tenant_id, code) DO NOTHING
    RETURNING * INTO v_acc;

    IF v_acc.account_id IS NOT NULL THEN
        RETURN v_acc.account_id;
    END IF;

    SELECT * INTO v_acc FROM ledger.accounts WHERE tenant_id = v_tenant AND code = p_code;
    IF (v_acc.name, v_acc.kind, v_acc.currency::text, v_acc.allow_negative)
       IS DISTINCT FROM (p_name, p_kind, p_currency, p_allow_negative) THEN
        RAISE EXCEPTION 'account "%" already exists with different attributes', p_code
            USING ERRCODE = '23505';
    END IF;
    RETURN v_acc.account_id;
END $$;

COMMENT ON FUNCTION ledger.open_account(text, text, text, text, boolean)
    IS 'Abre conta no tenant da sessão; idempotente por code';
ALTER FUNCTION ledger.open_account(text, text, text, text, boolean) OWNER TO ledger_owner;
REVOKE ALL ON FUNCTION ledger.open_account(text, text, text, text, boolean) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION ledger.open_account(text, text, text, text, boolean) TO app_rw;
