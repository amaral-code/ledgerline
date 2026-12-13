-- migrate:up

-- Invariante central: todo lançamento tem 2+ linhas, uma única moeda e soma zero.
-- É um CONSTRAINT TRIGGER DEFERRABLE INITIALLY DEFERRED: roda no COMMIT, quando
-- todas as linhas do lançamento já foram inseridas. Assim nenhum caminho
-- (função, INSERT manual, ferramenta de carga) consegue gravar lançamento desbalanceado.
CREATE FUNCTION ledger.assert_entry_balanced(p_entry_id uuid)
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
     WHERE p.entry_id = p_entry_id;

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

CREATE FUNCTION ledger.trg_postings_balanced()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
    PERFORM ledger.assert_entry_balanced(NEW.entry_id);
    RETURN NULL;
END $$;

CREATE FUNCTION ledger.trg_entry_has_postings()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
    PERFORM ledger.assert_entry_balanced(NEW.entry_id);
    RETURN NULL;
END $$;

CREATE CONSTRAINT TRIGGER postings_balanced
    AFTER INSERT ON ledger.postings
    DEFERRABLE INITIALLY DEFERRED
    FOR EACH ROW EXECUTE FUNCTION ledger.trg_postings_balanced();

-- Pega o cabeçalho sem nenhuma linha (que o trigger de postings não veria)
CREATE CONSTRAINT TRIGGER entry_has_postings
    AFTER INSERT ON ledger.journal_entries
    DEFERRABLE INITIALLY DEFERRED
    FOR EACH ROW EXECUTE FUNCTION ledger.trg_entry_has_postings();

-- Uma linha por conta por lançamento: mantém o saldo intermediário igual ao final
-- (ver account_balances) e deixa o lançamento legível.
CREATE UNIQUE INDEX postings_one_line_per_account
    ON ledger.postings (entry_id, account_id, posted_at);

-- migrate:down
DROP INDEX ledger.postings_one_line_per_account;
DROP TRIGGER entry_has_postings ON ledger.journal_entries;
DROP TRIGGER postings_balanced ON ledger.postings;
DROP FUNCTION ledger.trg_entry_has_postings();
DROP FUNCTION ledger.trg_postings_balanced();
DROP FUNCTION ledger.assert_entry_balanced(uuid);
