#!/usr/bin/env bash
# Recolector de respaldo (docker stats). Solo se usa si benchmarks/metrics/collect.sh (Juan José Rodas Mansilla) no existe.
# Uso: stats_fallback.sh start <salida.csv> <contenedor...>   |   stats_fallback.sh stop <salida.csv>
# CSV: epoch_s,contenedor,cpu_pct,mem_usada,mem_limite   (cpu_pct: 100 = 1 vCPU; una fila por contenedor y muestra)
set -uo pipefail
cmd="${1:?start|stop}"; csv="${2:?csv}"; shift 2 || true
case "$cmd" in
  start)
    echo "epoch_s,contenedor,cpu_pct,mem_usada,mem_limite" > "$csv"
    setsid "$0" _loop "$csv" "$@" >/dev/null 2>&1 &
    echo $! > "$csv.pid"
    ;;
  _loop)
    docker stats --format '{{.Name}},{{.CPUPerc}},{{.MemUsage}}' "$@" 2>/dev/null \
      | sed -u 's/\x1b\[[0-9;]*[A-Za-z]//g' \
      | while IFS= read -r l; do
          [[ -z "$l" ]] && continue
          n="${l%%,*}"; r="${l#*,}"; cpu="${r%%,*}"; mem="${r#*,}"
          echo "$(date +%s.%N),$n,${cpu%\%},${mem%% / *},${mem##* / }" >> "$csv"
        done
    ;;
  stop)
    if [[ -f "$csv.pid" ]]; then
      kill -- "-$(cat "$csv.pid")" 2>/dev/null || true   # el pid es lider de su propio grupo (setsid)
      rm -f "$csv.pid"
    fi
    ;;
esac
