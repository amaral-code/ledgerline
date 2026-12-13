SHELL := /bin/bash
DATABASE_URL ?= postgres://postgres:postgres@localhost:5432/ledgerline?sslmode=disable
DBMATE := dbmate --url "$(DATABASE_URL)" --migrations-dir db/migrations --no-dump-schema
# pg_prove não aceita query string na URL: usa a URL sem "?..."
TEST_URL := $(firstword $(subst ?, ,$(DATABASE_URL)))
PSQL := psql "$(DATABASE_URL)" -X -q -v ON_ERROR_STOP=1

.PHONY: up down migrate rollback functions db reset test

up:            ## sobe o Postgres 16 e espera ficar saudável
	docker compose up -d --wait

down:
	docker compose down -v

migrate:       ## aplica migrações pendentes (dbmate)
	$(DBMATE) --wait up

rollback:      ## desfaz a última migração
	$(DBMATE) rollback

functions:     ## (re)cria funções; arquivos idempotentes (CREATE OR REPLACE), em ordem
	@for f in db/functions/*.sql; do [ -e "$$f" ] || continue; echo "  $$f"; $(PSQL) -f "$$f"; done

db: migrate functions

reset:         ## apaga e recria o banco do zero
	$(DBMATE) drop; $(MAKE) db

test: db       ## testes pgTAP
	pg_prove --dbname "$(TEST_URL)" --ext .sql -r db/tests

maintain:      ## job diário: partições futuras (agende no cron/pg_cron)
	$(PSQL) -c "SELECT ledger.maintain_postings_partitions(3) AS created" -c "TABLE ledger.postings_partition_health"
	$(PSQL) -c "SELECT ledger.take_balance_snapshots() AS snapshots"
