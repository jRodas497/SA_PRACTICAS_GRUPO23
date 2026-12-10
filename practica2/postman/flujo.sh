#!/usr/bin/env bash
# Ejecuta con grpcurl el mismo flujo de la colección de Postman (postman/README.md), en el mismo orden,
# contra el servicio que esté escuchando en HOST. Sirve para cualquiera de los 4 lenguajes.
#
# Uso:  postman/flujo.sh [host:puerto]        por defecto localhost:50051
#       VER=1 postman/flujo.sh                además imprime cada comando y la respuesta completa
#       ESPERA_S=60 postman/flujo.sh          segundos máximos esperando SERVING antes del flujo (30)
#
# Salida: 0 todo correcto, 1 algún caso falló, 2 falta una herramienta, 3 el servicio no respondió.
set -euo pipefail

RAIZ="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HOST="${1:-${HOST:-localhost:50051}}"
VER="${VER:-0}"
ESPERA_S="${ESPERA_S:-30}"
DATASET="$RAIZ/data/eventos.json"
SVC="ticketera.v1.EventoService"
SALUD="grpc.health.v1.Health/Check"

for h in grpcurl jq; do
  command -v "$h" >/dev/null || { echo "falta la herramienta: $h (ver postman/README.md, sección Requisitos)" >&2; exit 2; }
done

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
CODIGO=0
APROBADOS=0
TOTAL=0

# Nombres de los códigos de estado gRPC que puede devolver este servicio; grpcurl sale con 64 + código.
estado() {
  case "$1" in
    0) echo OK ;; 67) echo INVALID_ARGUMENT ;; 68) echo DEADLINE_EXCEEDED ;; 69) echo NOT_FOUND ;;
    76) echo UNIMPLEMENTED ;; 78) echo UNAVAILABLE ;; 1) echo SIN_CONEXION ;; *) echo "salida_$1" ;;
  esac
}

# llamar <proto> <método> <mensaje JSON> [silencio]: deja la respuesta en $TMP/r, el error en $TMP/e y la salida en CODIGO
llamar() {
  local orden=(grpcurl -plaintext -connect-timeout 3 -max-time 5 -import-path "$RAIZ/proto" -proto "$1"
    -emit-defaults -d "$3" "$HOST" "$2")
  # el comando equivalente para copiarlo y ejecutarlo a mano desde la raíz del repositorio
  [[ "$VER" == 1 && -z "${4:-}" ]] && echo "    \$ grpcurl -plaintext -import-path proto -proto $1 -d '$3' $HOST $2"
  CODIGO=0
  "${orden[@]}" >"$TMP/r" 2>"$TMP/e" || CODIGO=$?
}

esperar_serving() {
  local limite=$((SECONDS + ESPERA_S))
  while :; do
    llamar health.proto "$SALUD" '{"service":""}' silencio
    [[ $CODIGO == 0 && "$(jq -r .status "$TMP/r")" == SERVING ]] && return 0
    ((SECONDS < limite)) || return 1
    sleep 0.5
  done
}

# caso <nombre> <estado esperado> <proto> <método> <mensaje> [JSON esperado]
caso() {
  local nombre="$1" esperado="$2" obtenido detalle="" bien=0
  llamar "$3" "$4" "$5"
  obtenido="$(estado "$CODIGO")"
  if [[ "$obtenido" == "$esperado" ]]; then
    bien=1
    if [[ $CODIGO == 0 && $# -ge 6 ]] && [[ "$(jq -S . "$TMP/r")" != "$(jq -S . <<<"$6")" ]]; then
      bien=0; detalle="la respuesta no coincide con data/eventos.json"
    fi
  else
    detalle="se esperaba $esperado"
  fi
  if [[ $CODIGO == 0 ]]; then
    # resumen de una línea: estado de salud, conteo del listado o id | nombre | fecha del evento
    detalle="${detalle:-$(jq -r 'if .status then "status: \(.status)"
      elif .eventos then "\(.eventos|length) eventos: \(.eventos[0].id) ... \(.eventos[-1].id)"
      else "\(.id) | \(.nombre) | \(.fecha)" end' "$TMP/r")}"
  else
    detalle="${detalle:-mensaje: $(sed -n 's/^ *Message: //p' "$TMP/e")}"
  fi
  TOTAL=$((TOTAL + 1))
  ((bien)) && APROBADOS=$((APROBADOS + 1))
  # el relleno se calcula con ${#nombre}, que cuenta caracteres; printf %-Ns cuenta bytes y descuadra las tildes
  printf '  %-5s %s%*s %-17s %s\n' "$( ((bien)) && echo PASA || echo FALLA)" "$nombre" $((37 - ${#nombre})) '' \
    "$obtenido" "$detalle"
  if [[ "$VER" == 1 ]]; then
    { [[ $CODIGO == 0 ]] && jq . "$TMP/r" || cat "$TMP/e"; } | sed 's/^/      /'
  fi
}

evento() { jq -c --arg id "$1" '.[] | select(.id == $id)' "$DATASET"; }

echo "Flujo de la colección contra $HOST (proto en $RAIZ/proto)"
if ! esperar_serving; then
  echo "el servicio no respondió SERVING en ${ESPERA_S} s: $(estado "$CODIGO") $(tr '\n' ' ' <"$TMP/e" | cut -c1-160)" >&2
  echo "revisa: docker ps, docker logs <contenedor>, que el puerto publicado sea el de HOST" >&2
  exit 3
fi

caso "01 Salud global"                    OK health.proto "$SALUD" '{"service":""}'          '{"status":"SERVING"}'
caso "02 Salud de EventoService"          OK health.proto "$SALUD" "{\"service\":\"$SVC\"}"  '{"status":"SERVING"}'
caso "03 Salud de servicio desconocido"   NOT_FOUND health.proto "$SALUD" '{"service":"otro"}'
caso "04 Listar eventos"                  OK evento.proto "$SVC/ListarEventos" '{}' "$(jq -c '{eventos: .[0:50]}' "$DATASET")"
caso "05 Obtener EVT-0001"                OK evento.proto "$SVC/ObtenerEvento" '{"id":"EVT-0001"}' "$(evento EVT-0001)"
caso "06 Obtener EVT-1000 (último)"       OK evento.proto "$SVC/ObtenerEvento" '{"id":"EVT-1000"}' "$(evento EVT-1000)"
caso "07 Obtener con id vacío"            INVALID_ARGUMENT evento.proto "$SVC/ObtenerEvento" '{"id":""}'
caso "08 Obtener NO-EXISTE"               NOT_FOUND evento.proto "$SVC/ObtenerEvento" '{"id":"NO-EXISTE"}'
caso "09 Obtener evt-0001 (minúsculas)"   NOT_FOUND evento.proto "$SVC/ObtenerEvento" '{"id":"evt-0001"}'
caso "10 Obtener EVT-1001 (fuera de rango)" NOT_FOUND evento.proto "$SVC/ObtenerEvento" '{"id":"EVT-1001"}'

echo "$APROBADOS de $TOTAL casos correctos"
((APROBADOS == TOTAL))
