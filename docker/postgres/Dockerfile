# Postgres 16 oficial + pgTAP (usado só em dev/CI para os testes)
FROM postgres:16
RUN apt-get update \
 && apt-get install -y --no-install-recommends postgresql-16-pgtap \
 && rm -rf /var/lib/apt/lists/*
