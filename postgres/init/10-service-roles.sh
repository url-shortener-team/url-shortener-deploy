#!/bin/sh
# Runs once, on an empty data volume. Each service gets its own role; it may
# create only its own schema (auth or links), and the migrations do so.
set -eu

psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname "$POSTGRES_DB" \
  -v auth_password="$AUTH_DB_PASSWORD" -v link_password="$LINK_DB_PASSWORD" <<'SQL'
CREATE ROLE auth LOGIN PASSWORD :'auth_password';
CREATE ROLE link LOGIN PASSWORD :'link_password';
GRANT CONNECT, CREATE ON DATABASE url_shortener TO auth, link;
REVOKE ALL ON SCHEMA public FROM PUBLIC;
SQL
