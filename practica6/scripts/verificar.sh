#!/usr/bin/env bash
# Revisa de punta a punta las métricas y las alertas en el clúster: targets arriba, reglas cargadas, configuración
# de Alertmanager, métricas de los tres servicios, lag de Pagos y órdenes creciendo. Cada fallo dice qué revisar.
#   scripts/verificar.sh            con tráfico corriendo (scripts/generar-trafico.sh iniciar)
# Sale con 1 si algo falla y con 0 si todo está bien; los avisos no cambian el resultado
set -euo pipefail
. "$(dirname "$0")/lib/comun.sh"
requiere kubectl curl jq
exigir_contexto

NS=observability
fallos=0
trap cerrar_reenvios EXIT

# bien MENSAJE: informa una comprobación que pasó
bien() {
    echo "  OK     $1"
}

# mal MENSAJE REVISAR: informa un fallo y qué mirar
mal() {
    echo "  FALLA  $1"
    echo "         Revisar: $2"
    fallos=$((fallos + 1))
}

# aviso MENSAJE: informa algo que conviene mirar sin contarlo como fallo
aviso() {
    echo "  AVISO  $1"
}

# consultar PROMQL: imprime el resultado de una consulta instantánea en JSON
consultar() {
    curl -sfG "http://127.0.0.1:$prometheus/api/v1/query" --data-urlencode "query=$1" | jq -c '.data.result' || echo '[]'
}

# valor PROMQL: imprime el primer valor de la consulta, o vacío si no hay series
valor() {
    consultar "$1" | jq -r '.[0].value[1] // empty'
}

echo "== Conexión con Prometheus y Alertmanager"
kubectl -n "$NS" get svc prometheus-operated alertmanager-operated >/dev/null 2>&1 ||
    falla "No están los Services de Prometheus y Alertmanager. Revisar: scripts/instalar-metricas.sh y kubectl -n $NS get pods"
reenviar "$NS" prometheus-operated 9090
prometheus=$puerto_local
reenviar "$NS" alertmanager-operated 9093
alertmanager=$puerto_local
bien "port-forward a Prometheus ($prometheus) y a Alertmanager ($alertmanager)"

echo "== Targets"
for job in ordenes inventario pagos otel-collector jaeger ticketera-kafka-exporter kube-state-metrics; do
    arriba=$(valor "min(up{job=\"$job\"})")
    case $arriba in
        1) bien "target $job arriba" ;;
        '') mal "no hay target $job" "el ServiceMonitor y las etiquetas del Service (kubectl get servicemonitor -A; Status > Targets en Prometheus)" ;;
        *) mal "el target $job está abajo" "que el pod responda en su puerto de métricas (kubectl get pods -A | grep $job)" ;;
    esac
done

echo "== Reglas"
reglas=$(curl -sf "http://127.0.0.1:$prometheus/api/v1/rules?type=alert" | jq -r '[.data.groups[].rules[].name] | unique | .[]' || true)
for alerta in TicketeraErroresAltos TicketeraP95Alto TicketeraPodReiniciandose TicketeraServicioSinMetricas TicketeraCollectorCaido; do
    if grep -qx "$alerta" <<<"$reglas"; then
        bien "regla $alerta cargada"
    else
        mal "falta la regla $alerta" "kubectl -n $NS get prometheusrule ticketera y los logs del operador (deploy/kube-prometheus-stack-operator)"
    fi
done
activas=$(curl -sf "http://127.0.0.1:$prometheus/api/v1/alerts" |
    jq -r '[.data.alerts[] | select(.labels.sistema == "ticketera") | "\(.labels.alertname)(\(.labels.service // "-")):\(.state)"] | join(" ")' || true)
if [ -z "$activas" ]; then
    bien "ninguna alerta de la ticketera activa"
else
    aviso "alertas de la ticketera activas o pendientes: $activas"
fi

echo "== Alertmanager"
original=$(curl -sf "http://127.0.0.1:$alertmanager/api/v2/status" | jq -r '.config.original // empty' || true)
if grep -q 'sistema="ticketera"' <<<"$original"; then
    canal=$(grep -oE '(discord|telegram|email)_configs' <<<"$original" | head -1)
    bien "la ruta de la ticketera va a ${canal%_configs}"
elif grep -q 'receiver: nulo' <<<"$original"; then
    aviso "Alertmanager sin canal: definir CANAL_ALERTAS y repetir scripts/instalar-metricas.sh"
else
    mal "Alertmanager no tiene la configuración de la ticketera" "el Secret alertmanager-kube-prometheus-stack-alertmanager y scripts/instalar-metricas.sh"
fi
plantilla=$(kubectl -n "$NS" get secret alertmanager-kube-prometheus-stack-alertmanager \
    -o jsonpath='{.data.grafana-url\.tmpl}' 2>/dev/null | base64 -d 2>/dev/null || true)
if grep -q 'ticketera.grafana_url' <<<"$plantilla"; then
    bien "plantilla con la URL de Grafana: $(grep -oE 'https?://[^{]+' <<<"$plantilla")"
else
    mal "falta grafana-url.tmpl en la configuración" "repetir scripts/instalar-metricas.sh"
fi
conectados=$(curl -sf "http://127.0.0.1:$prometheus/api/v1/alertmanagers" | jq '.data.activeAlertmanagers | length' || echo 0)
if [ "$conectados" -ge 1 ]; then
    bien "Prometheus envía a $conectados Alertmanager"
else
    mal "Prometheus no encuentra Alertmanager" "kubectl -n $NS get alertmanager y el pod alertmanager-kube-prometheus-stack-alertmanager-0"
fi

echo "== Métricas de los servicios"
for servicio in ordenes inventario pagos; do
    llamadas=$(valor "sum(ticketera_requests_total{service=\"$servicio\"})")
    if [ -n "$llamadas" ]; then
        bien "$servicio publica ticketera_requests_total ($llamadas llamadas)"
    else
        mal "$servicio no publica ticketera_requests_total" "que reciba tráfico (scripts/generar-trafico.sh estado) y su ServiceMonitor con honorLabels"
    fi
done
p95=$(valor 'histogram_quantile(0.95, sum by (le) (rate(ticketera_request_duration_seconds_bucket{service="ordenes"}[5m])))')
case $p95 in
    '' | NaN) aviso "sin p95 de Órdenes: falta tráfico de los últimos 5 minutos" ;;
    *) bien "p95 de Órdenes en 5 min: ${p95}s (el umbral de la alerta es 0.5 s)" ;;
esac
errores=$(valor 'sum(rate(ticketera_requests_total{code!="OK"}[5m])) / sum(rate(ticketera_requests_total[5m]))')
case $errores in
    '' | NaN) aviso "sin llamadas en los últimos 5 minutos" ;;
    0) bien "sin errores en los últimos 5 minutos" ;;
    *) aviso "fracción de llamadas con error en los últimos 5 minutos: $errores (el umbral de la alerta es 0.05)" ;;
esac

echo "== Kafka y órdenes"
lag=$(valor 'sum(kafka_consumergroup_lag{consumergroup="pagos", topic="ordenes.creadas"})')
if [ -z "$lag" ]; then
    mal "no hay kafka_consumergroup_lag de Pagos" "el target ticketera-kafka-exporter y que Pagos esté consumiendo (kubectl -n ticketera logs deploy/pagos)"
elif awk -v l="$lag" 'BEGIN { exit !(l > 100) }'; then
    aviso "el lag de Pagos es $lag: Pagos no alcanza a consumir"
else
    bien "lag de Pagos en ordenes.creadas: $lag"
fi
creadas=$(valor 'sum(increase(ticketera_orders_created_total[2m]))')
if [ -z "$creadas" ]; then
    mal "no existe ticketera_orders_created_total" "el target ordenes y /actuator/prometheus en el puerto 8081"
elif awk -v c="$creadas" 'BEGIN { exit !(c > 0) }'; then
    bien "órdenes creadas en los últimos 2 min: $creadas"
else
    mal "las órdenes no crecen en los últimos 2 minutos" "scripts/generar-trafico.sh estado y los logs WARN de Órdenes (kubectl -n ticketera logs deploy/ordenes)"
fi
pagadas=$(valor 'sum(increase(ticketera_payments_approved_total[2m]))')
if [ -n "$pagadas" ]; then
    bien "pagos aprobados en los últimos 2 min: $pagadas"
else
    aviso "sin ticketera_payments_approved_total de Pagos"
fi

echo
if [ "$fallos" -eq 0 ]; then
    echo "Todo bien"
else
    echo "$fallos comprobaciones fallaron"
    exit 1
fi
