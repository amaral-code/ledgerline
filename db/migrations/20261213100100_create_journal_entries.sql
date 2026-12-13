-- migrate:up
CREATE TABLE ledger.journal_entries (
    entry_id     uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
    tenant_id    uuid        NOT NULL,
    posted_at    timestamptz NOT NULL DEFAULT now(),
    description  text,
    reverses     uuid        REFERENCES ledger.journal_entries (entry_id),
    created_by   text        NOT NULL DEFAULT current_user,
    UNIQUE (tenant_id, entry_id),
    CHECK (reverses IS DISTINCT FROM entry_id)
);

-- Um lançamento só pode ser estornado uma vez
CREATE UNIQUE INDEX journal_entries_reverses_once
    ON ledger.journal_entries (reverses) WHERE reverses IS NOT NULL;

CREATE INDEX journal_entries_tenant_posted ON ledger.journal_entries (tenant_id, posted_at);

COMMENT ON TABLE  ledger.journal_entries IS 'Cabeçalho do lançamento contábil (o "fato"); as linhas ficam em postings';
COMMENT ON COLUMN ledger.journal_entries.reverses IS 'Preenchido no estorno: aponta para o lançamento original';

-- migrate:down
DROP TABLE ledger.journal_entries;
