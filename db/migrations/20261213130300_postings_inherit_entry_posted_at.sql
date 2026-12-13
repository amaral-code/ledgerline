-- migrate:up

-- Todo posting tem o MESMO posted_at do seu lançamento (FK composta).
-- Ganho: a checagem de "lançamento balanceado", que roda a cada linha no COMMIT,
-- passa a filtrar por posted_at e lê UMA partição em vez de todas.
ALTER TABLE ledger.journal_entries
    ADD CONSTRAINT journal_entries_tenant_entry_posted UNIQUE (tenant_id, entry_id, posted_at);

ALTER TABLE ledger.postings
    ADD CONSTRAINT postings_entry_same_posted_at
    FOREIGN KEY (tenant_id, entry_id, posted_at)
    REFERENCES ledger.journal_entries (tenant_id, entry_id, posted_at);

CREATE OR REPLACE FUNCTION ledger.assert_entry_balanced(p_entry_id uuid, p_posted_at timestamptz)
RETURNS void
LANGUAGE plpgsql
AS $$
DECLARE
    v_n        integer;
    v_sum      numeric;
    v_moedas   integer;
BEGIN
    SELECT count(*), coalesce(sum(p.amount), 0), count(DISTINCT a.currency)
      INTO v_n, v_sum, v_moedas
      FROM ledger.postings p
      JOIN ledger.accounts a ON a.account_id = p.account_id
     WHERE p.entry_id = p_entry_id
       AND p.posted_at = p_posted_at;        -- poda de partição

    IF v_n < 2 THEN
        RAISE EXCEPTION 'entry % has % posting(s); at least 2 required', p_entry_id, v_n
            USING ERRCODE = '23514', CONSTRAINT = 'entry_min_two_postings';
    END IF;
    IF v_moedas > 1 THEN
        RAISE EXCEPTION 'entry % mixes % currencies', p_entry_id, v_moedas
            USING ERRCODE = '23514', CONSTRAINT = 'entry_single_currency';
    END IF;
    IF v_sum <> 0 THEN
        RAISE EXCEPTION 'entry % is unbalanced (sum = %)', p_entry_id, v_sum
            USING ERRCODE = '23514', CONSTRAINT = 'entry_balanced';
    END IF;
END $$;
ALTER FUNCTION ledger.assert_entry_balanced(uuid, timestamptz) OWNER TO ledger_owner;
REVOKE ALL ON FUNCTION ledger.assert_entry_balanced(uuid, timestamptz) FROM PUBLIC;

CREATE OR REPLACE FUNCTION ledger.trg_postings_balanced() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    PERFORM ledger.assert_entry_balanced(NEW.entry_id, NEW.posted_at);
    RETURN NULL;
END $$;

CREATE OR REPLACE FUNCTION ledger.trg_entry_has_postings() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    PERFORM ledger.assert_entry_balanced(NEW.entry_id, NEW.posted_at);
    RETURN NULL;
END $$;

DROP FUNCTION ledger.assert_entry_balanced(uuid);

-- migrate:down
CREATE FUNCTION ledger.assert_entry_balanced(p_entry_id uuid)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    PERFORM ledger.assert_entry_balanced(p_entry_id,
        (SELECT posted_at FROM ledger.journal_entries WHERE entry_id = p_entry_id));
END $$;
ALTER FUNCTION ledger.assert_entry_balanced(uuid) OWNER TO ledger_owner;
CREATE OR REPLACE FUNCTION ledger.trg_postings_balanced() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN PERFORM ledger.assert_entry_balanced(NEW.entry_id); RETURN NULL; END $$;
CREATE OR REPLACE FUNCTION ledger.trg_entry_has_postings() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN PERFORM ledger.assert_entry_balanced(NEW.entry_id); RETURN NULL; END $$;
ALTER TABLE ledger.postings DROP CONSTRAINT postings_entry_same_posted_at;
ALTER TABLE ledger.journal_entries DROP CONSTRAINT journal_entries_tenant_entry_posted;
-- (a versão de 2 argumentos fica; é compatível)
