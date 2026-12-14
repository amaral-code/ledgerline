#!/usr/bin/env bash
# Migrações (dbmate) + funções (CREATE OR REPLACE, em ordem) + senha do usuário da API.
set -euo pipefail
: "${DATABASE_URL:?defina DATABASE_URL}"
dbmate --url "$DATABASE_URL" --migrations-dir db/migrations --no-dump-schema --wait up
for f in db/functions/*.sql; do
    psql "$DATABASE_URL" -X -q -v ON_ERROR_STOP=1 -f "$f"
done
psql "$DATABASE_URL" -X -q -v ON_ERROR_STOP=1 \
     -c "ALTER ROLE ledger_api PASSWORD '${LEDGER_API_PASSWORD:-ledger_api}'"
echo "banco pronto"
