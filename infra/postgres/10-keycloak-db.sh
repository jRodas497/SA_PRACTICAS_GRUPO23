#!/bin/bash
# Crea la base y el usuario de Keycloak, separados de los del Catálogo.
# Solo corre al inicializar un volumen vacío. Es idempotente.
set -euo pipefail
psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname "$POSTGRES_DB" \
  -v kcuser="$KC_DB_USER" -v kcpass="$KC_DB_PASSWORD" <<'SQL'
SELECT format('CREATE ROLE %I LOGIN PASSWORD %L', :'kcuser', :'kcpass')
WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = :'kcuser') \gexec
SELECT format('CREATE DATABASE keycloak OWNER %I', :'kcuser')
WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = 'keycloak') \gexec
SQL
