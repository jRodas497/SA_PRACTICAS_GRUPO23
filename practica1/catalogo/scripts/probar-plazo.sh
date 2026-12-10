#!/usr/bin/env bash
# Plazos HTTP: el servidor responde 504 DEADLINE_EXCEEDED y PostgreSQL cancela la consulta.
# La demora es real: otra sesión bloquea la tabla eventos. Requiere el entorno de catalogo/dev
# y el Catálogo con CATALOGO_HTTP_ENABLED=true y el plazo máximo por defecto (3000 ms).
#
#   DEV_USER_PASSWORD=... ./probar-plazo.sh
set -u

CATALOGO_URL="${CATALOGO_URL:-http://localhost:18081}"
KC_URL="${KC_URL:-http://localhost:18080}"
COMPOSE="$(dirname "$0")/../dev/docker-compose.yml"
: "${DEV_USER_PASSWORD:?Define DEV_USER_PASSWORD}"
fallas=0

sql() { docker compose -f "$COMPOSE" exec -T postgres sh -c "psql -U \"\$POSTGRES_USER\" -d \"\$POSTGRES_DB\" -tAc \"$1\""; }

pedir() { # método timeout_ms [cuerpo] -> "código segundos"
  curl -s -o /dev/null -w '%{http_code} %{time_total}' -X "$1" "$CATALOGO_URL/eventos" \
    -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
    ${2:+-H "X-Timeout-Ms: $2"} ${3:+-d "$3"}
}

verificar() { # descripción código_esperado segundos_máx "código segundos"
  set -- "$1" "$2" "$3" ${4}
  if [ "$4" = "$2" ] && awk "BEGIN{exit !($5 <= $3)}"; then printf 'OK    %-46s %s en %ss\n' "$1" "$4" "$5"
  else printf 'FALLA %-46s esperado %s en <=%ss, obtenido %s en %ss\n' "$1" "$2" "$3" "$4" "$5"; fallas=$((fallas + 1)); fi
}

TOKEN=$(curl -s "$KC_URL/realms/ticketera/protocol/openid-connect/token" -d grant_type=password \
  -d client_id=catalogo-dev-cli -d username=admin1 --data-urlencode "password=$DEV_USER_PASSWORD" \
  | sed -n 's/.*"access_token":"\([^"]*\)".*/\1/p')
[ -n "$TOKEN" ] || { echo "No se pudo obtener token de admin1"; exit 1; }

echo "== Tabla eventos bloqueada 12 s por otra sesión"
sql "BEGIN; LOCK TABLE eventos IN ACCESS EXCLUSIVE MODE; SELECT pg_sleep(12); COMMIT;" >/dev/null &
bloqueo=$!
sleep 1
verificar "cliente pide 1000 ms" 504 1.5 "$(pedir GET 1000)"
# Solo sesiones del Catálogo (driver JDBC) y nunca esta misma consulta de diagnóstico.
colgadas=$(sql "SELECT count(*) FROM pg_stat_activity WHERE state = 'active' AND pid <> pg_backend_pid() AND application_name = 'PostgreSQL JDBC Driver'")
if [ "$colgadas" = "0" ]; then echo "OK    PostgreSQL canceló la consulta (0 esperando)"
else echo "FALLA quedan $colgadas consultas del Catálogo esperando"; fallas=$((fallas + 1)); fi
verificar "sin cabecera: máximo del servidor (3000 ms)" 504 3.5 "$(pedir GET "")"
verificar "cliente pide 60000 ms: no amplía el máximo" 504 3.5 "$(pedir GET 60000)"
wait "$bloqueo"

echo "== Sin bloqueo"
verificar "lectura normal" 200 3 "$(pedir GET "")"
antes=$(sql "SELECT count(*) FROM eventos")
verificar "POST con plazo ya agotado (1 ms)" 504 3 \
  "$(pedir POST 1 '{"nombre":"No debe existir","fecha":"2026-12-20T02:00:00Z","ubicacion":"GT"}')"
despues=$(sql "SELECT count(*) FROM eventos")
if [ "$antes" = "$despues" ]; then echo "OK    la escritura no se inició ($antes eventos)"
else echo "FALLA se creó un evento con el plazo agotado"; fallas=$((fallas + 1)); fi

echo "== Fallas: $fallas"
[ "$fallas" -eq 0 ]
