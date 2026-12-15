#!/usr/bin/env bash
# Prueba de reintentos y DLQ del consumidor de pagos (T21): publica una orden cuya idempotencyKey empieza con
# falla-cobro-, que la pasarela simulada rechaza siempre con una falla técnica, y comprueba que el consumidor
# lo intentó 3 veces y la envió a ordenes.dlq sin cobrarla.
#
# Uso: scripts/test-dlq.sh [--veces 3]
#
# Con --veces N publica el mismo evento N veces: el primero va a la DLQ y los demás se ignoran como duplicados.
# Comprueba:
#   - ordenes.dlq tiene exactamente 1 OrdenDLQ con clave ordenId, de tipo COBRO_FALLIDO;
#   - el registro de cobros no tiene cobros de la orden y anota 3 intentos y enDLQ = true;
#   - pagos.procesados no tiene PagoProcesado de la orden;
#   - Redis tiene pagos:idempotency:<clave> = EN_DLQ|<ordenId>|<huella>;
#   - el grupo pagos no tiene pendientes en ordenes.creadas.
# Necesita el consumidor con COBRO_PREFIJO_FALLA en su valor por defecto (falla-cobro-).
#
# Sale con 0 si todo se cumplió, con 1 si una comprobación falló y con 2 si falta algo para empezar. Variables
# y evidencia como en scripts/test-duplicates.sh; la evidencia queda en evidence/dlq/<fecha-hora>.
set -euo pipefail

raiz="$(cd "$(dirname "$0")/.." && pwd)"
source "$raiz/scripts/lib/comun.sh"
source "$raiz/scripts/lib/kafka.sh"
source "$raiz/scripts/lib/pagos.sh"

NAMESPACE="${NAMESPACE:-ticketera-p3}"
LIMITE_SEGUNDOS="${LIMITE_SEGUNDOS:-300}"
marca="$(date +%Y%m%d-%H%M%S)"
evid="${EVIDENCIA_DIR:-$raiz/evidence/dlq/$marca}"
# "dlq-" después del prefijo: si siguiera un dígito (la fecha), la pasarela fallaría solo esa cantidad de veces
clave="falla-cobro-dlq-$marca"

veces=3
case "${1:-}" in
  "") ;;
  --veces) [[ "${2:-}" =~ ^[0-9]+$ ]] && ((${2} >= 1 && ${2} <= 1000)) || falla "--veces debe ser un número entre 1 y 1000"
    veces="$2" ;;
  -h | --ayuda) sed -n '6p' "$0" | sed 's/^# //'; exit 0 ;;
  *) falla "opción desconocida: $1. Uso: scripts/test-dlq.sh [--veces 3]" ;;
esac
[[ "$LIMITE_SEGUNDOS" =~ ^[0-9]+$ ]] || falla "LIMITE_SEGUNDOS debe ser un número de segundos"

requiere kubectl jq awk
preflight_kind
buscar_broker
preflight_consumidor
prefijo="$(k get deployment "$CONSUMIDOR" \
  -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="COBRO_PREFIJO_FALLA")].value}' || true)"
[[ -z "$prefijo" || "$prefijo" == falla-cobro- ]] ||
  falla "El consumidor tiene COBRO_PREFIJO_FALLA=$prefijo; esta prueba necesita falla-cobro-"

mkdir -p "$evid"
exec > >(tee -a "$evid/ejecucion.log") 2>&1
CONSOLA_LOG="$evid/kafka-consola.log"
printf 'Fecha: %s\nContexto: %s\nNamespace: %s\nCommit: %s\nClave: %s\nVeces: %s\n' "$(date -u +%FT%TZ)" "$contexto" \
  "$NAMESPACE" "$(git -C "$raiz" rev-parse --short HEAD 2>/dev/null || echo desconocido)" "$clave" "$veces" >"$evid/contexto.txt"
trap 'echo "Evidencia: $evid"' EXIT

ok() { echo "[OK] $1" | tee -a "$evid/resumen.txt" >&2; }
mal() {
  echo "[FALLA] $1" | tee -a "$evid/resumen.txt" >&2
  exit 1
}

bash "$raiz/scripts/publish-duplicates.sh" --veces "$veces" --idempotency-key "$clave" \
  >"$evid/publicacion.json" 2>"$evid/publicacion.log" || mal "La publicación falló: $(cat "$evid/publicacion.json")"
orden="$(jq -r .ordenId "$evid/publicacion.json")"
ok "$veces OrdenCreada con clave $clave (orden $orden) confirmados por Kafka"

fin=$((SECONDS + LIMITE_SEGUNDOS))
until [[ "$(por_clave "$TOPICO_ORDENES_DLQ" "$orden")" -ge 1 ]]; do
  ((SECONDS < fin)) || mal "Pasaron $LIMITE_SEGUNDOS s sin OrdenDLQ de la orden $orden"
  sleep 3
done
esperar_lag_cero "$evid/grupo-despues.txt" "$LIMITE_SEGUNDOS" || mal "El grupo $KAFKA_GROUP_ID sigue con pendientes"
ok "Grupo $KAFKA_GROUP_ID sin pendientes en $TOPICO_ORDENES_CREADAS"

dlq="$(por_clave "$TOPICO_ORDENES_DLQ" "$orden")"
consola --topic "$TOPICO_ORDENES_DLQ" --from-beginning --timeout-ms 10000 | grep -a -F "$orden" >"$evid/dlq.bin" || true
((dlq == 1)) || mal "Hay $dlq OrdenDLQ de la orden; debe haber 1 aunque se publicó $veces veces"
grep -a -q COBRO_FALLIDO "$evid/dlq.bin" || mal "El OrdenDLQ de la orden no es de tipo COBRO_FALLIDO"
ok "1 OrdenDLQ en $TOPICO_ORDENES_DLQ con clave $orden y tipo COBRO_FALLIDO"

cobros_orden "$clave" "$evid/cobros-orden.json" || mal "No se pudo consultar el registro de cobros"
jq -e '.cobros == 0 and .fallos.intentos == 3 and .fallos.enDLQ == true' "$evid/cobros-orden.json" >/dev/null ||
  mal "El registro de cobros no muestra 0 cobros, 3 intentos y enDLQ: $(cat "$evid/cobros-orden.json")"
ok "Registro de cobros: 0 cobros, 3 intentos fallidos ($(jq -r .fallos.ultimoError "$evid/cobros-orden.json")), enDLQ"

pagos="$(por_clave "$TOPICO_PAGOS_PROCESADOS" "$orden")"
((pagos == 0)) || mal "Hay $pagos PagoProcesado de una orden que no se pudo cobrar"
ok "Ningún PagoProcesado de la orden"

valor="$(redis_cli GET "pagos:idempotency:$clave" | tr -d '\r')"
echo "$valor" >"$evid/redis.txt"
[[ "$valor" == "EN_DLQ|$orden|"* ]] || mal "Redis tiene '$valor'; se esperaba EN_DLQ"
ok "Redis pagos:idempotency:$clave = EN_DLQ"

k logs "deploy/$CONSUMIDOR" >"$evid/log-consumidor.txt" 2>&1 || true
echo "Intentos en el log: $(grep -c 'falló el cobro simulado' "$evid/log-consumidor.txt" || true)" >>"$evid/resumen.txt"
