#!/usr/bin/env bash
# Provoca y corrige las fallas de trazas del ensayo, y las fallas controladas de los servicios.
#
# Uso:
#   scripts/fallas.sh collector-detener           el Collector queda en 0 réplicas
#   scripts/fallas.sh collector-restaurar
#   scripts/fallas.sh otlp-romper SERVICIO        el servicio envía sus trazas a un puerto donde nadie escucha
#   scripts/fallas.sh otlp-restaurar SERVICIO
#   scripts/fallas.sh latencia SERVICIO DURACION  por ejemplo 1500ms; 0s la apaga
#   scripts/fallas.sh errores SERVICIO TASA       de 0 a 1; 0 los apaga
#   scripts/fallas.sh estado
#
# SERVICIO: ordenes, inventario o pagos. Cada cambio reinicia el pod del servicio
set -euo pipefail
. "$(dirname "$0")/lib/comun.sh"
requiere kubectl
exigir_contexto

uso() { sed -n '2,/^set /p' "$0" | sed '$d; s/^# \{0,1\}//' >&2; exit 2; }
argumentos() { [ "$1" -eq "$2" ] || uso; }
cambiar() {
    validar_servicios "$1"
    kubectl -n ticketera set env "deploy/$1" "$2"
    kubectl -n ticketera rollout status "deploy/$1" --timeout=200s
}
variable() { # variable SERVICIO NOMBRE
    kubectl -n ticketera get deploy "$1" -o jsonpath="{.spec.template.spec.containers[0].env[?(@.name=='$2')].value}"
}

case ${1:-} in
    collector-detener)
        kubectl -n observability scale deploy/otel-collector --replicas=0
        ;;
    collector-restaurar)
        kubectl -n observability scale deploy/otel-collector --replicas=1
        kubectl -n observability rollout status deploy/otel-collector --timeout=120s
        ;;
    otlp-romper)
        argumentos $# 2
        cambiar "$2" OTEL_EXPORTER_OTLP_ENDPOINT=http://otel-collector.observability:4999
        ;;
    otlp-restaurar)
        argumentos $# 2
        cambiar "$2" OTEL_EXPORTER_OTLP_ENDPOINT=http://otel-collector.observability:4317
        ;;
    latencia)
        argumentos $# 3
        cambiar "$2" "FALLA_LATENCIA=$3"
        ;;
    errores)
        argumentos $# 3
        cambiar "$2" "FALLA_TASA_ERRORES=$3"
        ;;
    estado)
        kubectl -n observability get deploy otel-collector jaeger
        for s in $(kubectl -n ticketera get deploy -o name | sed 's#.*/##' | grep -xE 'ordenes|inventario|pagos'); do
            echo "$s: otlp=$(variable "$s" OTEL_EXPORTER_OTLP_ENDPOINT)" \
                "latencia=$(variable "$s" FALLA_LATENCIA) errores=$(variable "$s" FALLA_TASA_ERRORES)"
        done
        ;;
    *) uso ;;
esac
