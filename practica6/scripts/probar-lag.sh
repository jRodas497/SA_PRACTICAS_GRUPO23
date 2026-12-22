#!/usr/bin/env bash
# Demuestra que el lag de Pagos es real: detiene Pagos, publica compras sintéticas, muestra cómo sube el lag y
# cómo vuelve a cero al restaurar el servicio.
# Uso: scripts/probar-lag.sh [COMPRAS]   (30 por defecto)
#
# Deja Pagos detenido cerca de medio minuto: no correrlo mientras otro integrante hace una prueba
set -euo pipefail
. "$(dirname "$0")/lib/comun.sh"
requiere kubectl curl jq
exigir_contexto
compras=${1:-30}
[[ $compras =~ ^[1-9][0-9]*$ ]] || falla "COMPRAS debe ser un entero mayor que 0" 2

trap 'kubectl -n ticketera delete pod emisor-lag --ignore-not-found --wait=false >/dev/null
    kubectl -n ticketera scale deploy/pagos --replicas=1 >/dev/null; cerrar_reenvios' EXIT

reenviar kafka ticketera-kafka-exporter 9404
# lag: suma de las particiones de ordenes.creadas para el grupo pagos, tal como la publica el exporter
lag() {
    curl -sS --max-time 10 "http://127.0.0.1:$puerto_local/metrics" |
        awk '/^kafka_consumergroup_lag\{/ && /consumergroup="pagos"/ && /topic="ordenes.creadas"/ {s += $NF; n++}
             END {if (n) print s; else print "sin-datos"}'
}
esperar_lag() { # esperar_lag VALOR: hasta 60 s
    local actual
    for _ in $(seq 30); do
        actual=$(lag)
        echo "  $(date +%T) lag=$actual"
        [ "$actual" = "$1" ] && return
        sleep 2
    done
    falla "El lag no llegó a $1"
}

echo "Con Pagos al día:"
esperar_lag 0
echo "Pagos detenido; $compras compras sintéticas:"
kubectl -n ticketera scale deploy/pagos --replicas=0 >/dev/null
kubectl -n ticketera wait --for=delete pod -l app.kubernetes.io/name=pagos --timeout=60s >/dev/null
# El emisor va en su propio pod porque el de Pagos no está
kubectl -n ticketera run emisor-lag --image=ticketera/pagos:p6 --restart=Never --overrides="$(jq -n --arg n "$compras" '
    {spec: {automountServiceAccountToken: false, containers: [{name: "emisor-lag", image: "ticketera/pagos:p6",
        command: ["/app/emisor", "-n", $n], envFrom: [{configMapRef: {name: "configuracion-aplicaciones"}}],
        env: [{name: "OTEL_EXPORTER_OTLP_ENDPOINT", value: "http://otel-collector.observability:4317"}]}]}}')" >/dev/null
kubectl -n ticketera wait --for=jsonpath='{.status.phase}'=Succeeded pod/emisor-lag --timeout=60s >/dev/null
esperar_lag "$compras"
echo "Pagos restaurado:"
kubectl -n ticketera scale deploy/pagos --replicas=1 >/dev/null
esperar_lag 0
echo "Correcto: el lag subió a $compras y volvió a 0"
