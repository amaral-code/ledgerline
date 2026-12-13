-- migrate:up

-- Snapshot de saldo por conta num instante: saldo de tudo com posted_at < as_of.
-- balance_at(conta, t) = snapshot mais recente <= t + delta dos postings em [as_of, t].
-- Com snapshots diários o delta é no máximo 1 dia de postings, qualquer que seja o
-- tamanho do histórico (O(1) em relação ao total de linhas).
CREATE TABLE ledger.balance_snapshots (
    account_id  uuid        NOT NULL REFERENCES ledger.accounts (account_id),
    tenant_id   uuid        NOT NULL,
    as_of       timestamptz NOT NULL,
    balance     bigint      NOT NULL,
    taken_at    timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (account_id, as_of)
);
COMMENT ON TABLE ledger.balance_snapshots IS 'Saldo por conta de tudo com posted_at < as_of';

ALTER TABLE ledger.balance_snapshots OWNER TO ledger_owner;
ALTER TABLE ledger.balance_snapshots ENABLE ROW LEVEL SECURITY;
ALTER TABLE ledger.balance_snapshots FORCE ROW LEVEL SECURITY;
CREATE POLICY tenant_isolation ON ledger.balance_snapshots
    USING      (tenant_id = nullif(current_setting('app.tenant_id', true), '')::uuid)
    WITH CHECK (tenant_id = nullif(current_setting('app.tenant_id', true), '')::uuid);
REVOKE ALL ON ledger.balance_snapshots FROM PUBLIC;
GRANT SELECT ON ledger.balance_snapshots TO app_rw;

-- Job (papel privilegiado, todos os tenants). Incremental: parte do snapshot anterior.
-- Margem de segurança: posted_at = início da transação, então uma transação que
-- começou antes de as_of pode commitar DEPOIS. Só aceitamos as_of com 5 min de folga.
CREATE FUNCTION ledger.take_balance_snapshots(p_as_of timestamptz DEFAULT date_trunc('day', now()))
RETURNS integer
LANGUAGE plpgsql
AS $$
DECLARE
    n integer;
BEGIN
    IF p_as_of > now() - interval '5 minutes' THEN
        RAISE EXCEPTION 'as_of % is too recent: in-flight transactions may still commit before it', p_as_of
            USING ERRCODE = '22023';
    END IF;

    INSERT INTO ledger.balance_snapshots (account_id, tenant_id, as_of, balance)
    SELECT a.account_id, a.tenant_id, p_as_of,
           coalesce(prev.balance, 0) + coalesce(delta.s, 0)
    FROM ledger.accounts a
    LEFT JOIN LATERAL (
        SELECT s.as_of, s.balance FROM ledger.balance_snapshots s
        WHERE s.account_id = a.account_id AND s.as_of < p_as_of
        ORDER BY s.as_of DESC LIMIT 1
    ) prev ON true
    LEFT JOIN LATERAL (
        SELECT sum(p.amount) AS s FROM ledger.postings p
        WHERE p.account_id = a.account_id
          AND p.posted_at <  p_as_of
          AND p.posted_at >= coalesce(prev.as_of, '-infinity')
    ) delta ON true
    ON CONFLICT (account_id, as_of) DO NOTHING;

    GET DIAGNOSTICS n = ROW_COUNT;
    RETURN n;
END $$;
ALTER FUNCTION ledger.take_balance_snapshots(timestamptz) OWNER TO ledger_owner;
REVOKE ALL ON FUNCTION ledger.take_balance_snapshots(timestamptz) FROM PUBLIC;

-- migrate:down
DROP FUNCTION ledger.take_balance_snapshots(timestamptz);
DROP TABLE ledger.balance_snapshots;
