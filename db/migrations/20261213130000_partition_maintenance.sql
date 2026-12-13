-- migrate:up

-- Manutenção das partições mensais de postings.
--  * ensure_postings_partitions passa a entregar as partições ao ledger_owner.
--  * maintain_postings_partitions(n): garante o mês atual + n meses à frente.
--    Feita para rodar todo dia (cron / pg_cron / job do orquestrador); é idempotente.
--  * postings_partition_health: quantos meses à frente estão cobertos (alerta < 1).
-- Sem partição DEFAULT de propósito: um INSERT num mês sem partição FALHA alto,
-- em vez de cair numa DEFAULT que depois trava a criação da partição certa.
CREATE OR REPLACE FUNCTION ledger.ensure_postings_partitions(p_from date, p_to date)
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
            EXECUTE format('ALTER TABLE ledger.%I OWNER TO ledger_owner', part);
            created := created + 1;
        END IF;
        m := (m + interval '1 month')::date;
    END LOOP;
    RETURN created;
END $$;
ALTER FUNCTION ledger.ensure_postings_partitions(date, date) OWNER TO ledger_owner;

CREATE FUNCTION ledger.maintain_postings_partitions(p_months_ahead integer DEFAULT 3)
RETURNS integer
LANGUAGE sql
AS $$
    SELECT ledger.ensure_postings_partitions(
        date_trunc('month', now())::date,
        (date_trunc('month', now()) + make_interval(months => p_months_ahead))::date);
$$;
ALTER FUNCTION ledger.maintain_postings_partitions(integer) OWNER TO ledger_owner;
REVOKE ALL ON FUNCTION ledger.maintain_postings_partitions(integer) FROM PUBLIC;
COMMENT ON FUNCTION ledger.maintain_postings_partitions(integer) IS 'Job diário: garante partições do mês atual + N à frente';

CREATE VIEW ledger.postings_partition_health AS
WITH bounds AS (
    SELECT c.relname AS partition,
           (regexp_match(pg_get_expr(c.relpartbound, c.oid), 'FROM \(''([^'']+)''\)'))[1]::timestamptz AS starts_at
    FROM pg_inherits i
    JOIN pg_class c ON c.oid = i.inhrelid
    WHERE i.inhparent = 'ledger.postings'::regclass
)
SELECT count(*) FILTER (WHERE starts_at > date_trunc('month', now()))   AS months_ahead,
       max(starts_at)::date                                              AS last_partition_start,
       count(*)                                                          AS total_partitions
FROM bounds;
ALTER VIEW ledger.postings_partition_health OWNER TO ledger_owner;
COMMENT ON VIEW ledger.postings_partition_health IS 'Monitoramento: months_ahead < 1 = alerta (o próximo mês vai falhar)';

SELECT ledger.maintain_postings_partitions(3);

-- migrate:down
DROP VIEW ledger.postings_partition_health;
DROP FUNCTION ledger.maintain_postings_partitions(integer);
