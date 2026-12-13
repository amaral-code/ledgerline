-- migrate:up

-- Saldo corrente por conta, mantido por trigger a cada posting.
-- Serve a três coisas:
--   1. leitura O(1) do saldo atual;
--   2. ponto de lock por conta (FOR UPDATE) para serializar escritas concorrentes;
--   3. a regra "sem saldo negativo" vira um CHECK que o banco aplica em QUALQUER caminho.
CREATE TABLE ledger.account_balances (
    account_id      uuid        PRIMARY KEY REFERENCES ledger.accounts (account_id),
    tenant_id       uuid        NOT NULL,
    balance         bigint      NOT NULL DEFAULT 0,   -- soma bruta dos amounts (débito +, crédito -)
    normal_sign     smallint    NOT NULL,             -- cópia de accounts.normal_sign
    allow_negative  boolean     NOT NULL,             -- cópia de accounts.allow_negative
    version         bigint      NOT NULL DEFAULT 0,
    updated_at      timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT account_balances_no_negative CHECK (allow_negative OR balance * normal_sign >= 0)
);

COMMENT ON TABLE ledger.account_balances IS 'Saldo corrente derivado de postings (mantido por trigger)';
COMMENT ON CONSTRAINT account_balances_no_negative ON ledger.account_balances
    IS 'Saldo natural (balance * normal_sign) não pode ficar negativo se allow_negative = false';

-- Toda conta nasce com linha de saldo (e o ponto de lock já existe)
CREATE FUNCTION ledger.trg_accounts_sync_balance()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
    INSERT INTO ledger.account_balances (account_id, tenant_id, normal_sign, allow_negative)
    VALUES (NEW.account_id, NEW.tenant_id, NEW.normal_sign, NEW.allow_negative)
    ON CONFLICT (account_id) DO UPDATE
       SET normal_sign = EXCLUDED.normal_sign,
           allow_negative = EXCLUDED.allow_negative;
    RETURN NULL;
END $$;

CREATE TRIGGER accounts_sync_balance
    AFTER INSERT OR UPDATE OF kind, allow_negative ON ledger.accounts
    FOR EACH ROW EXECUTE FUNCTION ledger.trg_accounts_sync_balance();

CREATE FUNCTION ledger.trg_postings_apply_balance()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
    UPDATE ledger.account_balances
       SET balance = balance + NEW.amount,
           version = version + 1,
           updated_at = NEW.posted_at
     WHERE account_id = NEW.account_id;
    RETURN NULL;
END $$;

CREATE TRIGGER postings_apply_balance
    AFTER INSERT ON ledger.postings
    FOR EACH ROW EXECUTE FUNCTION ledger.trg_postings_apply_balance();

-- Backfill para contas/postings que já existam
INSERT INTO ledger.account_balances (account_id, tenant_id, balance, normal_sign, allow_negative)
SELECT a.account_id, a.tenant_id, coalesce(sum(p.amount), 0), a.normal_sign, a.allow_negative
FROM ledger.accounts a
LEFT JOIN ledger.postings p USING (account_id)
GROUP BY a.account_id;

-- migrate:down
DROP TRIGGER postings_apply_balance ON ledger.postings;
DROP TRIGGER accounts_sync_balance ON ledger.accounts;
DROP FUNCTION ledger.trg_postings_apply_balance();
DROP FUNCTION ledger.trg_accounts_sync_balance();
DROP TABLE ledger.account_balances;
