# Funciones de las pruebas del consumidor de pagos (test-duplicates.sh, test-dlq.sh). Necesita comun.sh y
# kafka.sh (y `broker`, de buscar_broker). Los valores por defecto son los de docs/config-p3.md.

CONSUMIDOR="${CONSUMIDOR:-consumidor-pagos}"
KAFKA_GROUP_ID="${KAFKA_GROUP_ID:-pagos}"
TOPICO_ORDENES_CREADAS="${TOPICO_ORDENES_CREADAS:-ordenes.creadas}"
TOPICO_PAGOS_PROCESADOS="${TOPICO_PAGOS_PROCESADOS:-pagos.procesados}"
TOPICO_ORDENES_DLQ="${TOPICO_ORDENES_DLQ:-ordenes.dlq}"
REDIS_DEPLOYMENT="${REDIS_DEPLOYMENT:-redis}"

# preflight_consumidor: el Deployment existe, tiene una réplica y su imagen trae /app/cobros
preflight_consumidor() {
  local replicas
  replicas="$(k get deployment "$CONSUMIDOR" -o jsonpath='{.spec.replicas}' 2>/dev/null || true)"
  [[ -n "$replicas" ]] || falla "No existe el Deployment $CONSUMIDOR en $NAMESPACE"
  [[ "$replicas" == 1 ]] || falla "El Deployment $CONSUMIDOR tiene $replicas réplicas; el registro de cobros admite una"
  k rollout status "deployment/$CONSUMIDOR" --timeout=180s >/dev/null ||
    falla "El Deployment $CONSUMIDOR no está listo"
  k exec "deploy/$CONSUMIDOR" -- /app/cobros resumen >/dev/null ||
    falla "No se pudo consultar /app/cobros dentro de $CONSUMIDOR (¿imagen ticketera/consumidor-pagos:dev cargada?)"
  k get deployment "$REDIS_DEPLOYMENT" >/dev/null || falla "No existe el Deployment $REDIS_DEPLOYMENT en $NAMESPACE"
}

# pod_consumidor: imprime el pod del consumidor que no está terminando (durante un Recreate puede haber dos)
pod_consumidor() {
  k get pods -l "app.kubernetes.io/name=$CONSUMIDOR" -o json |
    jq -r '[.items[] | select(.metadata.deletionTimestamp == null)][0].metadata.name // empty'
}

# esperar_consumidor_listo SEGUNDOS: espera el rollout y que el pod nuevo responda /healthz (readinessProbe)
esperar_consumidor_listo() {
  k rollout status "deployment/$CONSUMIDOR" --timeout="${1}s"
}

# configurar_failpoint PUNTO CLAVE | configurar_failpoint "": arma o desarma el failpoint y espera el pod nuevo.
# Cambiar el entorno del Deployment reinicia el pod (estrategia Recreate)
configurar_failpoint() {
  if [[ -n "$1" ]]; then
    k set env "deployment/$CONSUMIDOR" "PAGOS_FAILPOINT=$1" "PAGOS_FAILPOINT_CLAVE=$2" >/dev/null
  else
    k set env "deployment/$CONSUMIDOR" PAGOS_FAILPOINT- PAGOS_FAILPOINT_CLAVE- >/dev/null
  fi
  esperar_consumidor_listo 180
}

# esperar_log POD TEXTO SEGUNDOS: espera a que el log del pod contenga TEXTO. Devuelve 1 si no aparece
esperar_log() {
  local fin=$((SECONDS + $3))
  while ((SECONDS < fin)); do
    k logs "$1" 2>/dev/null | grep -q -F "$2" && return 0
    sleep 2
  done
  return 1
}

# grupo ARCHIVO: guarda el kafka-consumer-groups --describe del grupo del consumidor
grupo() {
  k exec "$broker" -c kafka -- /opt/kafka/bin/kafka-consumer-groups.sh --bootstrap-server "$KAFKA_BOOTSTRAP_SERVERS" \
    --describe --group "$KAFKA_GROUP_ID" >"$1" 2>&1 || true
}

# offset_confirmado ARCHIVO PARTICIÓN: CURRENT-OFFSET del grupo en ordenes.creadas-PARTICIÓN ("-" si no hay)
offset_confirmado() {
  awk -v t="$TOPICO_ORDENES_CREADAS" -v p="$2" '$2 == t && $3 == p { print $4; exit }' "$1"
}

# lag_total ARCHIVO: suma del LAG del grupo en ordenes.creadas. Una partición sin offset confirmado muestra
# LAG "-": si está vacía (LOG-END-OFFSET 0) no tiene pendientes; si tiene mensajes, el lag es desconocido ("?")
lag_total() {
  awk -v t="$TOPICO_ORDENES_CREADAS" '$2 == t {
      if ($6 ~ /^[0-9]+$/) { s += $6 } else if ($5 != "0") { d = 1 }
    }
    END { if (d) print "?"; else print s + 0 }' "$1"
}

# esperar_lag_cero ARCHIVO SEGUNDOS: espera a que el grupo no tenga mensajes pendientes en ordenes.creadas
esperar_lag_cero() {
  local fin=$((SECONDS + $2))
  while :; do
    grupo "$1"
    [[ "$(lag_total "$1")" == 0 ]] && return 0
    ((SECONDS < fin)) || return 1
    sleep 3
  done
}

# por_clave TÓPICO CLAVE: cuenta los mensajes del tópico cuya clave Kafka es CLAVE (el ordenId)
por_clave() {
  consola --topic "$1" --from-beginning --timeout-ms 10000 \
    --property print.key=true --property print.value=false | grep -c -x -F "$2" || true
}

# pago_ids ORDEN_ID: pagoId distintos en los PagoProcesado de la orden. En Avro un string viaja como UTF-8,
# así que el pagoId (pago-<uuid>) se puede buscar en los bytes
pago_ids() {
  consola --topic "$TOPICO_PAGOS_PROCESADOS" --from-beginning --timeout-ms 10000 |
    grep -a -F "$1" | grep -a -o -E 'pago-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}' | sort -u || true
}

# cobros_orden CLAVE ARCHIVO: lo que el registro de cobros sabe de la orden (JSON de /app/cobros)
cobros_orden() {
  k exec "deploy/$CONSUMIDOR" -- /app/cobros orden --clave "$1" >"$2"
}

# redis_cli ARGS...: corre redis-cli dentro del pod de Redis
redis_cli() {
  k exec "deploy/$REDIS_DEPLOYMENT" -c redis -- redis-cli "$@"
}
