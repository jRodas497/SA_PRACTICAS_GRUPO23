#!/usr/bin/env bash
# Genera .env con secretos aleatorios a partir de .env.example. No sobrescribe un .env existente.
set -euo pipefail
cd "$(dirname "$0")/.."
[ -e .env ] && { echo ".env ya existe; no se modifica."; exit 0; }
gen() { openssl rand -base64 24 | tr -d '/+=' | cut -c1-24; }
cp .env.example .env
for k in KC_ADMIN_PASSWORD KC_DB_PASSWORD DEV_USER_PASSWORD REPORTES_CLIENT_SECRET DB_PASSWORD; do
  sed -i "s|^${k}=.*|${k}=$(gen)|" .env
done
chmod 600 .env
echo ".env creado con secretos locales aleatorios (no versionar)."
