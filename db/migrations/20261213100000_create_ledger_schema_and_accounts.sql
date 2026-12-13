-- migrate:up
CREATE SCHEMA ledger;
COMMENT ON SCHEMA ledger IS 'Ledger de partidas dobradas: contas, lançamentos e saldos';

CREATE TABLE ledger.accounts (
    account_id      uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
    tenant_id       uuid        NOT NULL,
    code            text        NOT NULL CHECK (code ~ '^[a-z0-9][a-z0-9:._-]{0,63}$'),
    name            text        NOT NULL,
    kind            text        NOT NULL CHECK (kind IN ('asset', 'liability', 'equity', 'revenue', 'expense')),
    currency        char(3)     NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
    allow_negative  boolean     NOT NULL DEFAULT false,
    -- Sinal do saldo "natural": ativo/despesa crescem com débito (+),
    -- passivo/PL/receita crescem com crédito (-).
    normal_sign     smallint    GENERATED ALWAYS AS (CASE WHEN kind IN ('asset', 'expense') THEN 1 ELSE -1 END) STORED,
    created_at      timestamptz NOT NULL DEFAULT now(),
    UNIQUE (tenant_id, code),
    -- alvo de FK composta: garante que posting e conta são do mesmo tenant
    UNIQUE (tenant_id, account_id)
);

COMMENT ON TABLE  ledger.accounts IS 'Plano de contas por tenant';
COMMENT ON COLUMN ledger.accounts.allow_negative IS 'false = o saldo natural da conta nunca pode ficar abaixo de zero';
COMMENT ON COLUMN ledger.accounts.normal_sign IS '+1 para asset/expense, -1 para liability/equity/revenue';

-- migrate:down
DROP SCHEMA ledger CASCADE;
