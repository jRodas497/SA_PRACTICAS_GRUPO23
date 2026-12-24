#!/usr/bin/env bash
# Genera compras contra Órdenes con k6 dentro del clúster (Job trafico-compras en ticketera).
#   scripts/generar-trafico.sh iniciar [TASA] [DURACION]   TASA compras/s (1 por defecto), DURACION 30m por defecto
#   scripts/generar-trafico.sh estado                     muestra el Job y el final de su salida
#   scripts/generar-trafico.sh detener                    borra el Job
# Cada corrida usa claves nuevas y empieza en el asiento que toca según la hora. Con más de 2 compras/s la vuelta a
# los 1216 asientos dura menos que una reserva (10 min) y aparecen asientos ocupados, que cuentan como errores
set -euo pipefail
. "$(dirname "$0")/lib/comun.sh"

NS=ticketera
JOB=trafico-compras
IMAGEN_K6=grafana/k6:2.4.0

requiere kubectl docker
exigir_contexto

case ${1:-} in
    iniciar)
        tasa=${2:-${TASA:-1}}
        duracion=${3:-${DURACION:-30m}}
        if ! [[ $tasa =~ ^[0-9]+(\.[0-9]+)?$ ]] || ! awk -v t="$tasa" 'BEGIN { exit !(t > 0 && t <= 20) }'; then
            falla "TASA debe ser un número mayor que 0 y hasta 20: $tasa" 2
        fi
        [[ $duracion =~ ^[0-9]+(s|m|h)$ ]] || falla "DURACION va en segundos, minutos u horas, como 90s, 30m o 2h: $duracion" 2

        docker image inspect "$IMAGEN_K6" >/dev/null 2>&1 || docker pull "$IMAGEN_K6"
        cargar_imagen "$IMAGEN_K6"

        # El CSV y el proto se toman de sus carpetas, sin copiarlos
        kubectl -n "$NS" create configmap trafico-k6 \
            --from-file=compras.js="$P6_DIR/trafico/compras.js" \
            --from-file=orden.proto="$P6_DIR/servicios/ordenes/proto/orden.proto" \
            --from-file=asientos.csv="$P6_DIR/servicios/inventario/fixtures/asientos.csv" \
            --dry-run=client -o yaml | kubectl apply -f -

        kubectl -n "$NS" delete job "$JOB" --ignore-not-found --wait
        manifiesto=$(<"$P6_DIR/trafico/job.yaml")
        manifiesto=${manifiesto//__TASA__/$tasa}
        manifiesto=${manifiesto//__DURACION__/$duracion}
        printf '%s\n' "$manifiesto" | kubectl apply -f -
        echo "Tráfico iniciado: $tasa compras/s durante $duracion"
        echo "Salida: kubectl -n $NS logs -f job/$JOB"
        ;;
    estado)
        kubectl -n "$NS" get job,pods -l app.kubernetes.io/name=trafico
        kubectl -n "$NS" logs "job/$JOB" --tail 30 2>/dev/null || echo "No hay Job de tráfico"
        ;;
    detener)
        kubectl -n "$NS" delete job "$JOB" --ignore-not-found --wait
        ;;
    *) falla "Uso: scripts/generar-trafico.sh iniciar [TASA] [DURACION] | estado | detener" 2 ;;
esac
