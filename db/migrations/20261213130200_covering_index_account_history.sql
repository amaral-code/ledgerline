-- migrate:up

-- balance_at, extrato da conta e snapshots filtram por (account_id, posted_at) e
-- só leem amount. Com INCLUDE (amount) o Postgres responde por index-only scan,
-- sem visitar o heap das partições.
-- Em produção, crie partição a partição com CREATE INDEX CONCURRENTLY e depois
-- ATTACH no índice do pai (CREATE INDEX ON ONLY ...) para não travar escrita.
CREATE INDEX postings_account_history
    ON ledger.postings (account_id, posted_at) INCLUDE (amount);

-- migrate:down
DROP INDEX ledger.postings_account_history;
