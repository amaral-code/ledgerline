-- ledger.post_entry: ÚNICA porta de escrita de lançamentos.
--
-- payload:
--   {
--     "description": "Depósito via Pix",
--     "postings": [
--       {"account": "cash",            "amount":  1000},   -- débito  (código da conta…)
--       {"account_id": "<uuid>",       "amount": -1000}    -- crédito (…ou uuid)
--     ]
--   }
--
-- Garante, nesta ordem:
--   1. payload bem formado (2+ linhas, amount inteiro ≠ 0, uma linha por conta)
--   2. contas existem no tenant da sessão
--   3. uma moeda só e soma zero (o constraint trigger confere de novo no COMMIT)
--   4. saldo: as contas são travadas em ordem de account_id (evita deadlock) e o
--      CHECK de account_balances barra saldo negativo onde não é permitido.
--
-- idempotency_key (opcional): mesma chave + mesmo payload -> devolve o entry_id
-- original sem gravar nada; mesma chave + payload diferente -> erro LG409.
-- Corrida entre duas requisições com a mesma chave: o INSERT ... ON CONFLICT da
-- segunda espera a primeira terminar; se ela commitou, a segunda lê o resultado.
CREATE OR REPLACE FUNCTION ledger.post_entry(payload jsonb, idempotency_key text DEFAULT NULL)
RETURNS uuid
LANGUAGE plpgsql
-- Roda como ledger_owner (dono das tabelas, sujeito a FORCE RLS): a aplicação
-- não tem INSERT nas tabelas, só EXECUTE aqui. search_path fixo contra hijack.
SECURITY DEFINER
SET search_path = pg_catalog, ledger, pg_temp
AS $$
DECLARE
    v_tenant    uuid := ledger.current_tenant();
    v_entry     uuid := gen_random_uuid();
    v_now       timestamptz := now();
    v_refs      text[];
    v_accounts  uuid[];
    v_amounts   bigint[];
    v_currs     text[];
    v_missing   text;
    v_hash      bytea;
    v_prev      ledger.idempotency_keys;
BEGIN
    IF idempotency_key IS NOT NULL THEN
        v_hash := sha256(convert_to(payload::text, 'UTF8'));   -- jsonb::text já é normalizado

        INSERT INTO ledger.idempotency_keys (tenant_id, key, request_hash, entry_id)
        VALUES (v_tenant, idempotency_key, v_hash, v_entry)
        ON CONFLICT (tenant_id, key) DO NOTHING;

        IF NOT FOUND THEN
            SELECT * INTO v_prev FROM ledger.idempotency_keys
             WHERE tenant_id = v_tenant AND key = idempotency_key;
            IF v_prev.request_hash <> v_hash THEN
                RAISE EXCEPTION 'idempotency key "%" was already used with a different payload', idempotency_key
                    USING ERRCODE = 'LG409';
            END IF;
            RETURN v_prev.entry_id;            -- replay: nada novo é gravado
        END IF;
    END IF;

    IF jsonb_typeof(payload -> 'postings') IS DISTINCT FROM 'array'
       OR jsonb_array_length(payload -> 'postings') < 2 THEN
        RAISE EXCEPTION 'payload.postings must be an array with at least 2 items'
            USING ERRCODE = '22023';
    END IF;

    -- Linhas do payload com a conta resolvida (por código ou uuid), em arrays paralelos.
    -- Arrays em vez de tabela temporária: nada de DDL/catálogo a cada chamada.
    SELECT array_agg(coalesce(l.item ->> 'account', l.item ->> 'account_id') ORDER BY l.seq),
           array_agg(a.account_id ORDER BY l.seq),
           array_agg(CASE WHEN jsonb_typeof(l.item -> 'amount') = 'number'
                           AND (l.item ->> 'amount') ~ '^-?\d+$'
                          THEN (l.item ->> 'amount')::bigint END ORDER BY l.seq),
           array_agg(a.currency ORDER BY l.seq)
      INTO v_refs, v_accounts, v_amounts, v_currs
      FROM jsonb_array_elements(payload -> 'postings') WITH ORDINALITY AS l(item, seq)
      LEFT JOIN ledger.accounts a
             ON a.tenant_id = v_tenant
            AND (a.code = l.item ->> 'account' OR a.account_id::text = l.item ->> 'account_id');

    IF EXISTS (SELECT 1 FROM unnest(v_amounts) x WHERE x IS NULL OR x = 0) THEN
        RAISE EXCEPTION 'every posting needs an integer, non-zero "amount" (minor units)'
            USING ERRCODE = '22023';
    END IF;

    SELECT string_agg(coalesce(r, '?'), ', ') INTO v_missing
      FROM unnest(v_refs, v_accounts) AS u(r, acc) WHERE acc IS NULL;
    IF v_missing IS NOT NULL THEN
        RAISE EXCEPTION 'account(s) not found: %', v_missing USING ERRCODE = 'P0002';
    END IF;

    IF (SELECT count(DISTINCT x) FROM unnest(v_accounts) x) <> cardinality(v_accounts) THEN
        RAISE EXCEPTION 'an account may appear only once per entry' USING ERRCODE = '22023';
    END IF;
    IF (SELECT count(DISTINCT x) FROM unnest(v_currs) x) > 1 THEN
        RAISE EXCEPTION 'all postings of an entry must share one currency'
            USING ERRCODE = '23514', CONSTRAINT = 'entry_single_currency';
    END IF;
    IF (SELECT sum(x) FROM unnest(v_amounts) x) <> 0 THEN
        RAISE EXCEPTION 'entry is unbalanced (sum = %)', (SELECT sum(x) FROM unnest(v_amounts) x)
            USING ERRCODE = '23514', CONSTRAINT = 'entry_balanced';
    END IF;

    -- Trava os saldos envolvidos SEMPRE na mesma ordem: transferências A->B e B->A
    -- concorrentes esperam uma pela outra em vez de entrar em deadlock.
    PERFORM 1 FROM ledger.account_balances
     WHERE account_id = ANY (v_accounts)
     ORDER BY account_id
       FOR UPDATE;

    INSERT INTO ledger.journal_entries (entry_id, tenant_id, posted_at, description)
    VALUES (v_entry, v_tenant, v_now, payload ->> 'description');

    INSERT INTO ledger.postings (entry_id, tenant_id, account_id, amount, posted_at)
    SELECT v_entry, v_tenant, acc, amt, v_now
      FROM unnest(v_accounts, v_amounts) AS u(acc, amt)
     ORDER BY acc;

    RETURN v_entry;
END $$;

COMMENT ON FUNCTION ledger.post_entry(jsonb, text) IS 'Grava um lançamento balanceado; retorna entry_id';

ALTER FUNCTION ledger.post_entry(jsonb, text) OWNER TO ledger_owner;
REVOKE ALL ON FUNCTION ledger.post_entry(jsonb, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION ledger.post_entry(jsonb, text) TO app_rw;
