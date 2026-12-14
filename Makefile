SHELL := /bin/bash
DATABASE_URL ?= postgres://postgres:postgres@localhost:5432/ledgerline?sslmode=disable
DBMATE := dbmate --url "$(DATABASE_URL)" --migrations-dir db/migrations --no-dump-schema
# pg_prove não aceita query string na URL: usa a URL sem "?..."
TEST_URL := $(firstword $(subst ?, ,$(DATABASE_URL)))
PSQL := psql "$(DATABASE_URL)" -X -q -v ON_ERROR_STOP=1

.PHONY: stack demo up down migrate rollback functions db reset test api test-api load

stack:         ## sobe tudo (postgres + migrações + API em :8000) só com Docker
	docker compose up -d --build --wait

demo:          ## tour da API conferindo as garantias (precisa de `make stack`)
	./bench/demo.sh

up:            ## só o Postgres 16 (para desenvolver com dbmate local)
	docker compose up -d --build --wait postgres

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

APP_DATABASE_URL ?= postgres://ledger_api:ledger_api@localhost:5432/ledgerline?sslmode=disable

api:           ## sobe a API em :8000 (uvicorn, 4 workers)
	cd api && APP_DATABASE_URL="$(APP_DATABASE_URL)" uvicorn ledgerline_api.main:app --port 8000 --workers 4

test-api:      ## testes de integração da API contra o banco local
	cd api && APP_DATABASE_URL="$(APP_DATABASE_URL)" python -m pytest -q

load:          ## carga k6 na API (precisa de `make api` rodando)
	K6_NO_USAGE_REPORT=true k6 run -e BASE_URL=http://localhost:8000 -e RATE=$(or $(RATE),300) bench/k6/transfers.js
