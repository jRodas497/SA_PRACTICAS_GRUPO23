#!/usr/bin/env bash
# Pruebas de autenticación y autorización del Catálogo HTTP con tokens reales de Keycloak.
# Requiere el entorno de catalogo/dev levantado y el Catálogo con CATALOGO_HTTP_ENABLED=true.
#
#   DEV_USER_PASSWORD=... ./probar-jwt-keycloak.sh
#   KC_ADMIN_USER=... KC_ADMIN_PASSWORD=...  -> agrega la prueba de issuer incorrecto
#   ESPERAR_VENCIMIENTO=1                    -> agrega la prueba de token vencido (~6 min)
set -u

CATALOGO_URL="${CATALOGO_URL:-http://localhost:18081}"
KC_URL="${KC_URL:-http://localhost:18080}"
: "${DEV_USER_PASSWORD:?Define DEV_USER_PASSWORD}"
fallas=0

token() { # realm cliente usuario contraseña
  curl -s "$KC_URL/realms/$1/protocol/openid-connect/token" \
    -d grant_type=password -d client_id="$2" -d username="$3" --data-urlencode "password=$4" \
    | sed -n 's/.*"access_token":"\([^"]*\)".*/\1/p'
}

estado() { # método ruta token [cuerpo]
  local auth=()
  [ -n "$3" ] && auth=(-H "Authorization: Bearer $3")
  curl -s -o /dev/null -w '%{http_code}' -X "$1" "$CATALOGO_URL$2" "${auth[@]}" \
    -H 'Content-Type: application/json' ${4:+-d "$4"}
}

verificar() { # descripción esperado obtenido
  if [ "$2" = "$3" ]; then printf 'OK    %-48s %s\n' "$1" "$3"
  else printf 'FALLA %-48s esperado %s, obtenido %s\n' "$1" "$2" "$3"; fallas=$((fallas + 1)); fi
}

EVENTO='{"nombre":"Prueba JWT","descripcion":"","fecha":"2026-12-20T02:00:00Z","ubicacion":"Guatemala"}'

# Evento existente para las rutas con {id}.
admin=$(token ticketera catalogo-dev-cli admin1 "$DEV_USER_PASSWORD")
[ -n "$admin" ] || { echo "No se pudo obtener token de admin1"; exit 1; }
id=$(curl -s -X POST "$CATALOGO_URL/eventos" -H "Authorization: Bearer $admin" \
  -H 'Content-Type: application/json' -d "$EVENTO" | sed -n 's/.*"id":"\([^"]*\)".*/\1/p')
[ -n "$id" ] || { echo "No se pudo crear el evento de prueba"; exit 1; }

echo "== Matriz de roles"
#           usuario       listar obtener crear cancelar
while read -r usuario listar obtener crear cancelar; do
  t=$(token ticketera catalogo-dev-cli "$usuario" "$DEV_USER_PASSWORD")
  verificar "$usuario GET /eventos" "$listar" "$(estado GET /eventos "$t")"
  verificar "$usuario GET /eventos/{id}" "$obtener" "$(estado GET "/eventos/$id" "$t")"
  verificar "$usuario POST /eventos" "$crear" "$(estado POST /eventos "$t" "$EVENTO")"
  verificar "$usuario PATCH /eventos/{id}/cancelar" "$cancelar" "$(estado PATCH "/eventos/$id/cancelar" "$t")"
done <<'MATRIZ'
comprador1    200 200 403 403
organizador1  200 200 201 403
admin1        200 200 201 200
sinrol1       403 403 403 403
MATRIZ

echo "== Tokens inválidos"
verificar "sin token" 401 "$(estado GET /eventos "")"
verificar "token malformado" 401 "$(estado GET /eventos "no-es-un-jwt")"
alterado="${admin%?????}AAAAA"
verificar "firma alterada" 401 "$(estado GET /eventos "$alterado")"
otra_aud=$(token ticketera admin-cli comprador1 "$DEV_USER_PASSWORD")
verificar "audiencia incorrecta (cliente admin-cli)" 401 "$(estado GET /eventos "$otra_aud")"

if [ -n "${KC_ADMIN_PASSWORD:-}" ]; then
  otro_iss=$(token master admin-cli "${KC_ADMIN_USER:-admin}" "$KC_ADMIN_PASSWORD")
  verificar "issuer incorrecto (realm master)" 401 "$(estado GET /eventos "$otro_iss")"
fi

if [ "${ESPERAR_VENCIMIENTO:-0}" = "1" ]; then
  viejo=$(token ticketera catalogo-dev-cli comprador1 "$DEV_USER_PASSWORD")
  verificar "token recién emitido" 200 "$(estado GET /eventos "$viejo")"
  echo "   esperando 6 min 10 s (5 min de vida + 60 s de tolerancia de reloj)..."
  sleep 370
  verificar "token vencido" 401 "$(estado GET /eventos "$viejo")"
fi

echo "== Fallas: $fallas"
[ "$fallas" -eq 0 ]
