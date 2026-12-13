-- Relatórios. Todos rodam com RLS (SECURITY DEFINER como ledger_owner, que
-- está sob FORCE RLS): só enxergam o tenant da sessão.

-- Balancete (trial balance) em p_at: débitos e créditos por conta.
-- Invariante contábil: por moeda, sum(debit) = sum(credit).
-- p_at = NULL usa o saldo corrente (account_balances, O(contas));
-- com data, usa balance_at() por conta (snapshot + delta).
CREATE OR REPLACE FUNCTION ledger.trial_balance(p_at timestamptz DEFAULT NULL)
RETURNS TABLE (account_id uuid, code text, kind text, currency char(3), debit bigint, credit bigint)
LANGUAGE sql STABLE
SECURITY DEFINER
SET search_path = pg_catalog, ledger, pg_temp
AS $$
    WITH raw AS (
        SELECT a.account_id, a.code, a.kind, a.currency,
               CASE WHEN p_at IS NULL THEN b.balance
                    ELSE ledger.balance_at(a.account_id, p_at) * a.normal_sign   -- volta ao saldo bruto
               END AS gross
          FROM ledger.accounts a
          JOIN ledger.account_balances b USING (account_id)
         WHERE a.tenant_id = ledger.current_tenant()
    )
    SELECT account_id, code, kind, currency,
           greatest(gross, 0)  AS debit,
           greatest(-gross, 0) AS credit
      FROM raw
     WHERE gross <> 0
     ORDER BY currency, code
$$;

-- Razão (extrato) de uma conta com saldo corrente via janela.
-- O saldo de abertura vem de balance_at(p_from - 1µs); a janela acumula a partir dele.
CREATE OR REPLACE FUNCTION ledger.account_statement(
    p_account_id uuid,
    p_from       timestamptz,
    p_to         timestamptz DEFAULT now()
)
RETURNS TABLE (posted_at timestamptz, entry_id uuid, description text, amount bigint, running_balance bigint)
LANGUAGE sql STABLE
SECURITY DEFINER
SET search_path = pg_catalog, ledger, pg_temp
AS $$
    WITH acc AS (
        SELECT normal_sign,
               ledger.balance_at(account_id, p_from - interval '1 microsecond') AS opening
          FROM ledger.accounts WHERE account_id = p_account_id
    )
    SELECT p.posted_at, p.entry_id, e.description,
           p.amount * acc.normal_sign AS amount,
           acc.opening + sum(p.amount * acc.normal_sign)
               OVER (ORDER BY p.posted_at, p.entry_id ROWS UNBOUNDED PRECEDING) AS running_balance
      FROM acc
      JOIN ledger.postings p ON p.account_id = p_account_id
                            AND p.posted_at >= p_from AND p.posted_at <= p_to
      JOIN ledger.journal_entries e
        ON e.tenant_id = p.tenant_id AND e.entry_id = p.entry_id AND e.posted_at = p.posted_at
     ORDER BY p.posted_at, p.entry_id
$$;

-- Conciliação: para cada snapshot mais recente, compara com a soma real dos
-- postings anteriores ao as_of e com o saldo corrente. Linhas devolvidas = divergências.
CREATE OR REPLACE FUNCTION ledger.reconcile_balances()
RETURNS TABLE (account_id uuid, check_name text, expected bigint, actual bigint)
LANGUAGE sql STABLE
SECURITY DEFINER
SET search_path = pg_catalog, ledger, pg_temp
AS $$
    -- Soma por conta via índice (account_id, posted_at) INCLUDE (amount): postings não tem
    -- índice por tenant_id, e um filtro por tenant aqui viraria seq scan na tabela inteira.
    WITH totals AS (
        SELECT b.account_id, t.total
          FROM ledger.account_balances b
          CROSS JOIN LATERAL (SELECT coalesce(sum(p.amount), 0) AS total
                                FROM ledger.postings p WHERE p.account_id = b.account_id) t
         WHERE b.tenant_id = ledger.current_tenant()
    ),
    last_snap AS (   -- último snapshot de cada conta pela PK (account_id, as_of)
        SELECT b.account_id, s.as_of, s.balance
          FROM ledger.account_balances b
          CROSS JOIN LATERAL (SELECT as_of, balance FROM ledger.balance_snapshots s
                               WHERE s.account_id = b.account_id
                               ORDER BY as_of DESC LIMIT 1) s
         WHERE b.tenant_id = ledger.current_tenant()
    )
    SELECT b.account_id, 'account_balances = sum(postings)', t.total, b.balance
      FROM ledger.account_balances b
      JOIN totals t USING (account_id)
     WHERE b.balance <> t.total
    UNION ALL
    SELECT s.account_id, 'snapshot = sum(postings < as_of)',
           (SELECT coalesce(sum(p.amount), 0) FROM ledger.postings p
             WHERE p.account_id = s.account_id AND p.posted_at < s.as_of),
           s.balance
      FROM last_snap s
     WHERE s.balance <> (SELECT coalesce(sum(p.amount), 0) FROM ledger.postings p
                          WHERE p.account_id = s.account_id AND p.posted_at < s.as_of)
$$;

DO $$
DECLARE f text;
BEGIN
    FOREACH f IN ARRAY ARRAY[
        'ledger.trial_balance(timestamptz)',
        'ledger.account_statement(uuid, timestamptz, timestamptz)',
        'ledger.reconcile_balances()'
    ] LOOP
        EXECUTE format('ALTER FUNCTION %s OWNER TO ledger_owner', f);
        EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC', f);
        EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO app_rw', f);
    END LOOP;
END $$;

COMMENT ON FUNCTION ledger.trial_balance(timestamptz) IS 'Balancete por conta; por moeda débitos = créditos';
COMMENT ON FUNCTION ledger.account_statement(uuid, timestamptz, timestamptz) IS 'Razão com saldo corrente (sum() OVER)';
COMMENT ON FUNCTION ledger.reconcile_balances() IS 'Divergências entre snapshots/saldos e a soma dos postings (vazio = ok)';
