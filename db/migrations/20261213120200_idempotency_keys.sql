-- migrate:up

-- Idempotência por tenant: a mesma Idempotency-Key com o MESMO payload devolve o
-- lançamento já criado; com payload DIFERENTE é conflito (a API responde 409).
-- O hash é do jsonb normalizado (chaves ordenadas, sem espaço), então
-- {"a":1,"b":2} e { "b":2, "a":1 } são o mesmo pedido.
CREATE TABLE ledger.idempotency_keys (
    tenant_id     uuid        NOT NULL,
    key           text        NOT NULL CHECK (length(key) BETWEEN 1 AND 255),
    request_hash  bytea       NOT NULL,
    entry_id      uuid        NOT NULL,
    created_at    timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (tenant_id, key),
    -- deferida: a chave é reservada ANTES de o lançamento existir (trava a corrida)
    FOREIGN KEY (tenant_id, entry_id) REFERENCES ledger.journal_entries (tenant_id, entry_id)
        DEFERRABLE INITIALLY DEFERRED
);

COMMENT ON TABLE ledger.idempotency_keys IS 'Idempotency-Key -> lançamento criado; hash do payload detecta reuso indevido';

ALTER TABLE ledger.idempotency_keys OWNER TO ledger_owner;
ALTER TABLE ledger.idempotency_keys ENABLE ROW LEVEL SECURITY;
ALTER TABLE ledger.idempotency_keys FORCE ROW LEVEL SECURITY;
CREATE POLICY tenant_isolation ON ledger.idempotency_keys
    USING      (tenant_id = nullif(current_setting('app.tenant_id', true), '')::uuid)
    WITH CHECK (tenant_id = nullif(current_setting('app.tenant_id', true), '')::uuid);
REVOKE ALL ON ledger.idempotency_keys FROM PUBLIC;

-- migrate:down
DROP TABLE ledger.idempotency_keys;
