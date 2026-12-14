# Imagem de ferramentas: psql + dbmate. Roda migrações e funções num container
# one-shot, para quem clona o repo não precisar instalar nada além do Docker.
FROM postgres:16
ARG DBMATE_VERSION=2.39.0
ADD --chmod=755 https://github.com/amacneil/dbmate/releases/download/v${DBMATE_VERSION}/dbmate-linux-amd64 /usr/local/bin/dbmate
WORKDIR /app
COPY db ./db
COPY docker/tools/migrate.sh ./migrate.sh
ENTRYPOINT ["bash", "./migrate.sh"]
