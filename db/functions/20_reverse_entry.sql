-- ledger.reverse_entry: corrige um lançamento criando o ESPELHO dele (sinais invertidos).
-- Nunca altera nem apaga o original: o histórico fica auditável.
--   - só uma vez por lançamento (índice único journal_entries_reverses_once);
--   - não estorna um estorno (para "desfazer o estorno", lance de novo);
--   - passa pelas mesmas travas de saldo: estornar um depósito já gasto falha.
CREATE OR REPLACE FUNCTION ledger.reverse_entry(p_entry_id uuid, p_description text DEFAULT NULL)
RETURNS uuid
LANGUAGE plpgsql
-- Roda como ledger_owner (dono das tabelas, sujeito a FORCE RLS): a aplicação
-- não tem INSERT nas tabelas, só EXECUTE aqui. search_path fixo contra hijack.
SECURITY DEFINER
SET search_path = pg_catalog, ledger, pg_temp
AS $$
DECLARE
    v_tenant   uuid := ledger.current_tenant();
    v_orig     ledger.journal_entries;
    v_new      uuid := gen_random_uuid();
    v_now      timestamptz := now();
BEGIN
    SELECT * INTO v_orig
      FROM ledger.journal_entries
     WHERE entry_id = p_entry_id AND tenant_id = v_tenant;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'entry % not found', p_entry_id USING ERRCODE = 'P0002';
    END IF;
    IF v_orig.reverses IS NOT NULL THEN
        RAISE EXCEPTION 'entry % is itself a reversal and cannot be reversed', p_entry_id
            USING ERRCODE = '22023';
    END IF;
    IF EXISTS (SELECT 1 FROM ledger.journal_entries WHERE reverses = p_entry_id) THEN
        RAISE EXCEPTION 'entry % was already reversed', p_entry_id
            USING ERRCODE = '23505', CONSTRAINT = 'journal_entries_reverses_once';
    END IF;

    PERFORM 1 FROM ledger.account_balances
     WHERE account_id IN (SELECT account_id FROM ledger.postings WHERE entry_id = p_entry_id)
     ORDER BY account_id
       FOR UPDATE;

    INSERT INTO ledger.journal_entries (entry_id, tenant_id, posted_at, description, reverses)
    VALUES (v_new, v_tenant, v_now,
            coalesce(p_description, 'Estorno: ' || coalesce(v_orig.description, p_entry_id::text)),
            p_entry_id);

    INSERT INTO ledger.postings (entry_id, tenant_id, account_id, amount, posted_at)
    SELECT v_new, v_tenant, account_id, -amount, v_now
      FROM ledger.postings
     WHERE entry_id = p_entry_id
       AND posted_at = v_orig.posted_at      -- poda: lê só a partição do original
     ORDER BY account_id;

    RETURN v_new;
END $$;

COMMENT ON FUNCTION ledger.reverse_entry(uuid, text) IS 'Cria o lançamento espelho; retorna o entry_id do estorno';

ALTER FUNCTION ledger.reverse_entry(uuid, text) OWNER TO ledger_owner;
REVOKE ALL ON FUNCTION ledger.reverse_entry(uuid, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION ledger.reverse_entry(uuid, text) TO app_rw;
