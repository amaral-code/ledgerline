-- migrate:up

-- Ledger é append-only: correção só por estorno (reverse_entry).
-- Os triggers barram UPDATE/DELETE/TRUNCATE até para quem tem privilégio na tabela;
-- na Semana 3 os privilégios também são revogados (defesa em camadas).
CREATE FUNCTION ledger.trg_forbid_mutation()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
    RAISE EXCEPTION '% on %.% is not allowed: the ledger is append-only (use reverse_entry)',
                    TG_OP, TG_TABLE_SCHEMA, TG_TABLE_NAME
        USING ERRCODE = '55000';
END $$;

CREATE TRIGGER postings_append_only
    BEFORE UPDATE OR DELETE ON ledger.postings
    FOR EACH ROW EXECUTE FUNCTION ledger.trg_forbid_mutation();
CREATE TRIGGER postings_no_truncate
    BEFORE TRUNCATE ON ledger.postings
    FOR EACH STATEMENT EXECUTE FUNCTION ledger.trg_forbid_mutation();

CREATE TRIGGER journal_entries_append_only
    BEFORE UPDATE OR DELETE ON ledger.journal_entries
    FOR EACH ROW EXECUTE FUNCTION ledger.trg_forbid_mutation();
CREATE TRIGGER journal_entries_no_truncate
    BEFORE TRUNCATE ON ledger.journal_entries
    FOR EACH STATEMENT EXECUTE FUNCTION ledger.trg_forbid_mutation();

-- migrate:down
DROP TRIGGER journal_entries_no_truncate ON ledger.journal_entries;
DROP TRIGGER journal_entries_append_only ON ledger.journal_entries;
DROP TRIGGER postings_no_truncate ON ledger.postings;
DROP TRIGGER postings_append_only ON ledger.postings;
DROP FUNCTION ledger.trg_forbid_mutation();
