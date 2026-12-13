-- ledger.balance_at: saldo de uma conta em qualquer instante (inclusive).
-- snapshot mais recente com as_of <= ts  +  soma dos postings em [as_of, ts].
-- Retorna o saldo NATURAL (já multiplicado por normal_sign): carteira com
-- R$ 10 de crédito aparece como +1000, que é o que o usuário espera ver.
CREATE OR REPLACE FUNCTION ledger.balance_at(p_account_id uuid, p_ts timestamptz DEFAULT now())
RETURNS bigint
LANGUAGE plpgsql STABLE
SECURITY DEFINER
SET search_path = pg_catalog, ledger, pg_temp
AS $$
DECLARE
    v_sign  smallint;
    v_snap  ledger.balance_snapshots;
    v_delta bigint;
BEGIN
    SELECT normal_sign INTO v_sign FROM ledger.accounts WHERE account_id = p_account_id;   -- RLS filtra
    IF NOT FOUND THEN
        RAISE EXCEPTION 'account % not found', p_account_id USING ERRCODE = 'P0002';
    END IF;

    SELECT * INTO v_snap FROM ledger.balance_snapshots
     WHERE account_id = p_account_id AND as_of <= p_ts
     ORDER BY as_of DESC LIMIT 1;

    SELECT coalesce(sum(amount), 0) INTO v_delta FROM ledger.postings
     WHERE account_id = p_account_id
       AND posted_at >= coalesce(v_snap.as_of, '-infinity')
       AND posted_at <= p_ts;

    RETURN (coalesce(v_snap.balance, 0) + v_delta) * v_sign;
END $$;

COMMENT ON FUNCTION ledger.balance_at(uuid, timestamptz) IS 'Saldo natural da conta em p_ts (snapshot + delta)';
ALTER FUNCTION ledger.balance_at(uuid, timestamptz) OWNER TO ledger_owner;
REVOKE ALL ON FUNCTION ledger.balance_at(uuid, timestamptz) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION ledger.balance_at(uuid, timestamptz) TO app_rw;
