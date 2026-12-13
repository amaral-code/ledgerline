-- migrate:up
CREATE TABLE ledger.postings (
    posting_id  bigint      GENERATED ALWAYS AS IDENTITY,
    entry_id    uuid        NOT NULL,
    tenant_id   uuid        NOT NULL,
    account_id  uuid        NOT NULL,
    amount      bigint      NOT NULL CHECK (amount <> 0),   -- centavos; débito > 0, crédito < 0
    posted_at   timestamptz NOT NULL,
    PRIMARY KEY (posting_id, posted_at),
    -- FKs compostas com tenant_id: impossível ligar posting a conta/lançamento de outro tenant
    FOREIGN KEY (tenant_id, entry_id)   REFERENCES ledger.journal_entries (tenant_id, entry_id),
    FOREIGN KEY (tenant_id, account_id) REFERENCES ledger.accounts (tenant_id, account_id)
) PARTITION BY RANGE (posted_at);

COMMENT ON TABLE  ledger.postings IS 'Linhas do lançamento. Particionada por mês de posted_at.';
COMMENT ON COLUMN ledger.postings.amount IS 'Valor em unidades mínimas (centavos). Débito > 0, crédito < 0.';

CREATE INDEX postings_entry ON ledger.postings (entry_id);

-- Cria as partições mensais que faltam no intervalo [p_from, p_to]. Idempotente.
CREATE FUNCTION ledger.ensure_postings_partitions(p_from date, p_to date)
RETURNS integer
LANGUAGE plpgsql
AS $$
DECLARE
    m       date := date_trunc('month', p_from);
    created integer := 0;
    part    text;
BEGIN
    WHILE m <= p_to LOOP
        part := format('postings_%s', to_char(m, 'YYYY_MM'));
        IF to_regclass(format('ledger.%I', part)) IS NULL THEN
            EXECUTE format(
                'CREATE TABLE ledger.%I PARTITION OF ledger.postings FOR VALUES FROM (%L) TO (%L)',
                part, m, (m + interval '1 month')::date);
            created := created + 1;
        END IF;
        m := (m + interval '1 month')::date;
    END LOOP;
    RETURN created;
END $$;

COMMENT ON FUNCTION ledger.ensure_postings_partitions IS 'Cria partições mensais de postings que ainda não existem';

SELECT ledger.ensure_postings_partitions(
    (date_trunc('month', now()) - interval '12 months')::date,
    (date_trunc('month', now()) + interval '3 months')::date);

-- migrate:down
DROP FUNCTION ledger.ensure_postings_partitions(date, date);
DROP TABLE ledger.postings;
