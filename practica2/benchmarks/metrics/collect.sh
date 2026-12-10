#!/usr/bin/env bash
# Recolector de CPU y memoria con la interfaz que espera scripts/benchmark.sh (docs/metodologia.md §6):
#   collect.sh start <dir_corrida> <contenedor_servicio> <contenedor_generador>
#   collect.sh stop  <dir_corrida>
# start muestrea por la API de Docker (collect.py) al servicio, al generador y a ticketera-k6; si la API no
# responde, usa scripts/lib/stats_fallback.sh (docker stats) y lo deja escrito en collector.env.
# stop detiene el muestreo, espera a que termine de escribir y genera resources.json e image.json (resumen.py).
# Salidas en <dir_corrida>: stats.csv, collector.env, collector.log, resources.json, image.json.
set -euo pipefail

AQUI="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RESPALDO="$AQUI/../../scripts/lib/stats_fallback.sh"
K6_CTR=ticketera-k6
uso() { echo "uso: collect.sh start <dir> <contenedor> <generador> | collect.sh stop <dir>" >&2; exit 2; }

accion="${1:-}"; dir="${2:-}"
[[ -n "$dir" ]] || uso

case "$accion" in
  start)
    ctr="${3:-}"; gen="${4:-}"
    [[ -n "$ctr" && -n "$gen" ]] || uso
    mkdir -p "$dir"
    run="${dir#*/raw/}"                                   # p. ej. java/obtener/flash/run-1
    {
      echo "SERVICIO=$ctr"; echo "GENERADOR=$gen"; echo "RUN=$run"; echo "INICIO=$(date -u +%FT%T.%3NZ)"
    } > "$dir/collector.env"
    if python3 "$AQUI/collect.py" ping; then
      setsid python3 "$AQUI/collect.py" muestrear "$dir/stats.csv" "$run" "$ctr" "$gen" "$K6_CTR" \
        > /dev/null 2> "$dir/collector.log" &
      echo $! > "$dir/collector.pid"
      echo "HERRAMIENTA=api-docker (collect.py, 1 muestra por segundo y contenedor)" >> "$dir/collector.env"
    else
      echo "la API de Docker no respondió en ${DOCKER_HOST:-/var/run/docker.sock}; se usa docker stats" > "$dir/collector.log"
      "$RESPALDO" start "$dir/stats.csv" "$ctr" "$gen"
      echo "HERRAMIENTA=docker-stats (respaldo stats_fallback.sh)" >> "$dir/collector.env"
    fi
    ;;
  stop)
    [[ -f "$dir/collector.env" ]] || { echo "collect.sh: $dir no tiene un recolector iniciado" >&2; exit 1; }
    ctr="$(sed -n 's/^SERVICIO=//p' "$dir/collector.env")"
    if [[ -f "$dir/collector.pid" ]]; then
      pid="$(cat "$dir/collector.pid")"
      kill -TERM -- "-$pid" 2>/dev/null || kill -TERM "$pid" 2>/dev/null || true
      for _ in $(seq 50); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done   # hasta 5 s
      kill -0 "$pid" 2>/dev/null && echo "AVISO: collect.py no terminó en 5 s" >> "$dir/collector.log"
      rm -f "$dir/collector.pid"
    else
      "$RESPALDO" stop "$dir/stats.csv"
    fi
    echo "FIN=$(date -u +%FT%T.%3NZ)" >> "$dir/collector.env"
    python3 "$AQUI/resumen.py" "$dir" "$ctr" 2>> "$dir/collector.log" \
      || echo "AVISO: resumen.py falló, ver $dir/collector.log" >&2
    ;;
  *) uso ;;
esac
