#!/usr/bin/env bash
# Venta flash con k6 gRPC: rampa de 0 a MAX_VUS VUs en RAMP_S segundos (más MESETA_S opcional).
# Antes, un calentamiento de WARMUP_S con la misma rampa que se guarda aparte y nunca se mide.
# Lo llama scripts/benchmark.sh (escenario flash) con variables de entorno; a mano también acepta
# los argumentos <rpc> <dir_salida>, igual que benchmarks/ghz/run_ghz.sh.
#
# Uso:  [VARIABLES] benchmarks/k6/run_flash.sh [rpc] [dir_salida]
# Interfaz de docs/metodologia.md (sección 6):
#   RPC=obtener|listar  OUT_DIR=<dir>  TARGET=eventos:50051  NETWORK=ticketera-net
#   MAX_VUS=500  RAMP_S=60  WARMUP_S=30
# Propias (con valor por defecto):
#   MESETA_S=0  TIMEOUT_S=5  PAUSA_MS=0  VALIDAR_CADA=1000  LOADGEN_CPUS=8 (mismo límite que ghz)
#   PAYLOADS_DIR=benchmarks/ghz/payloads  CRUDO=filtrado|completo|no  K6_IMAGE=grafana/k6:2.4.0@sha256:...
# Salida en OUT_DIR: k6-summary.json, k6-generador.json, k6-stats.csv, k6-raw.csv.gz, k6.stdout,
#   k6.stderr, k6.exitcode, k6-params.env, measure.start/end y lo mismo de warmup (ver README.md).
# Salida del script: 0 bien; 1 sin resumen; 2 parámetros o payload inválidos; 3 con meseta y sin
# llegar a MAX_VUS. Los errores gRPC del servicio son resultados, no fallos del script.
set -euo pipefail

RPC="${1:-${RPC:-}}"
OUT="${2:-${OUT_DIR:-}}"
[[ -n "$RPC" && -n "$OUT" ]] || { echo "uso: [RPC=.. OUT_DIR=..] run_flash.sh [rpc] [dir_salida]" >&2; exit 2; }
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

TARGET="${TARGET:-eventos:50051}"
NETWORK="${NETWORK:-ticketera-net}"
MAX_VUS="${MAX_VUS:-500}"; RAMP_S="${RAMP_S:-60}"; MESETA_S="${MESETA_S:-0}"; WARMUP_S="${WARMUP_S:-30}"
TIMEOUT_S="${TIMEOUT_S:-5}"; PAUSA_MS="${PAUSA_MS:-0}"; VALIDAR_CADA="${VALIDAR_CADA:-1000}"
LOADGEN_CPUS="${LOADGEN_CPUS:-8}"
PAYLOADS_DIR="${PAYLOADS_DIR:-$ROOT/benchmarks/ghz/payloads}"
CRUDO="${CRUDO:-filtrado}"
K6_IMAGE="${K6_IMAGE:-grafana/k6:2.4.0@sha256:d41bb79cd8de5a7ad619b53570e3712633e8bff0937010a5c6c57a4747e7a276}"
K6_CTR=ticketera-k6
STATS="$ROOT/scripts/lib/stats_fallback.sh"

case "$RPC" in obtener|listar) ;; *) echo "RPC invalido: $RPC (usar obtener o listar)" >&2; exit 2 ;; esac
for v in MAX_VUS RAMP_S MESETA_S WARMUP_S TIMEOUT_S PAUSA_MS VALIDAR_CADA; do
  [[ "${!v}" =~ ^[0-9]+$ ]] || { echo "$v debe ser un entero >= 0: ${!v}" >&2; exit 2; }
done
[[ "$LOADGEN_CPUS" =~ ^[0-9]+(\.[0-9]+)?$ ]] || { echo "LOADGEN_CPUS invalido: $LOADGEN_CPUS" >&2; exit 2; }
case "$CRUDO" in filtrado|completo) SALIDA=(--out csv=/out/k6-raw.csv) ;; no) SALIDA=() ;;
  *) echo "CRUDO invalido: $CRUDO (filtrado, completo o no)" >&2; exit 2 ;; esac
[[ -f "$PAYLOADS_DIR/$RPC.json" ]] || { echo "[k6] falta $PAYLOADS_DIR/$RPC.json (payloads de ghz)" >&2; exit 2; }

mkdir -p "$OUT"
OUT_ABS="$(cd "$OUT" && pwd)"
PAYLOADS_ABS="$(cd "$PAYLOADS_DIR" && pwd)"

# Si se interrumpe, no quedan ni el contenedor de k6 ni el muestreo de CPU.
limpiar() {
  docker rm -f "$K6_CTR" >/dev/null 2>&1 || true
  [[ -f "$OUT_ABS/k6-stats.csv.pid" ]] && "$STATS" stop "$OUT_ABS/k6-stats.csv"
  return 0
}
trap limpiar EXIT
trap 'exit 130' INT TERM

# k6 corre en su propio contenedor (nombre fijo, para poder medirlo) en la red del servicio, con el
# límite de CPU del generador y el usuario del anfitrión. $1 = fase, $2 = rampa, $3 = meseta,
# $4 = archivo de resumen; el resto son argumentos de k6. Deja el contenedor corriendo.
k6start() {
  local fase=$1 rampa=$2 meseta=$3 resumen=$4; shift 4
  docker rm -f "$K6_CTR" >/dev/null 2>&1 || true
  docker run -d --name "$K6_CTR" --network "$NETWORK" --cpus "$LOADGEN_CPUS" --user "$(id -u):$(id -g)" \
    -v "$ROOT/proto:/proto:ro" -v "$PAYLOADS_ABS:/payloads:ro" \
    -v "$ROOT/benchmarks/k6:/k6:ro" -v "$OUT_ABS:/out" \
    -e RPC="$RPC" -e TARGET="$TARGET" -e FASE="$fase" -e MAX_VUS="$MAX_VUS" \
    -e RAMP_S="$rampa" -e MESETA_S="$meseta" -e TIMEOUT_S="$TIMEOUT_S" -e PAUSA_MS="$PAUSA_MS" \
    -e VALIDAR_CADA="$VALIDAR_CADA" -e RESUMEN="/out/$resumen" \
    "$K6_IMAGE" run --quiet "$@" /k6/flash.js >/dev/null
}
# Espera a k6, guarda su consola en $1.stdout/.stderr y devuelve su código de salida.
k6wait() {
  local rc
  rc="$(docker wait "$K6_CTR")" || rc=1
  docker logs "$K6_CTR" > "$OUT_ABS/$1.stdout" 2> "$OUT_ABS/$1.stderr" || true
  docker rm "$K6_CTR" >/dev/null 2>&1 || true
  return "$rc"
}

cat > "$OUT_ABS/k6-params.env" <<PARAMS
TARGET=$TARGET
RPC=$RPC
PAYLOAD=${PAYLOADS_DIR#"$ROOT"/}/$RPC.json
MAX_VUS=$MAX_VUS
RAMP_S=$RAMP_S
MESETA_S=$MESETA_S
WARMUP_S=$WARMUP_S
TIMEOUT_S=$TIMEOUT_S
PAUSA_MS=$PAUSA_MS
VALIDAR_CADA=$VALIDAR_CADA
LOADGEN_CPUS=$LOADGEN_CPUS
CRUDO=$CRUDO
CONEXION=una por VU, reutilizada
K6_IMAGE=$K6_IMAGE
COMMIT=$(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null || echo desconocido)
PARAMS

if (( WARMUP_S > 0 )); then
  echo "[k6] calentamiento ${WARMUP_S}s, 0->${MAX_VUS} VUs ($RPC)"
  date -u +%FT%T.%3NZ > "$OUT_ABS/warmup.start"
  { k6start calentamiento "$WARMUP_S" 0 warmup-summary.json && k6wait warmup; } || true
  date -u +%FT%T.%3NZ > "$OUT_ABS/warmup.end"
fi

echo "[k6] medicion ${RAMP_S}s de rampa + ${MESETA_S}s de meseta, 0->${MAX_VUS} VUs ($RPC)"
date -u +%FT%T.%3NZ > "$OUT_ABS/measure.start"
rc=0
if k6start medicion "$RAMP_S" "$MESETA_S" k6-summary.json "${SALIDA[@]}"; then
  [[ -x "$STATS" ]] && "$STATS" start "$OUT_ABS/k6-stats.csv" "$K6_CTR"
  k6wait k6 || rc=$?
  [[ -f "$OUT_ABS/k6-stats.csv.pid" ]] && "$STATS" stop "$OUT_ABS/k6-stats.csv"
else
  rc=125
fi
date -u +%FT%T.%3NZ > "$OUT_ABS/measure.end"
echo "$rc" > "$OUT_ABS/k6.exitcode"
[[ -f "$OUT_ABS/k6.stdout" ]] && cat "$OUT_ABS/k6.stdout"

# CPU del generador (100 = 1 núcleo). La rampa sube la carga, así que se juzga con el quinto de
# muestras más alto: si su media llega al 90 % del límite, se midió al generador y no al servicio.
if [[ -s "$OUT_ABS/k6-stats.csv" ]]; then
  awk -F, 'NR > 1 && $3 ~ /^[0-9.]+$/ { print $3 }' "$OUT_ABS/k6-stats.csv" | sort -n \
    | awk -v cpus="$LOADGEN_CPUS" '{ v[NR] = $1; s += $1 } END {
        if (NR == 0) { print "{\"muestras\": 0}"; exit }
        k = int(NR / 5); if (k < 1) k = 1
        for (i = NR - k + 1; i <= NR; i++) t += v[i]
        printf "{\"cpus_limite\": %s, \"muestras\": %d, \"cpu_media_pct\": %.1f, \"cpu_max_pct\": %.1f, ", cpus, NR, s / NR, v[NR]
        printf "\"cpu_media_quinto_mayor_pct\": %.1f, \"saturado\": %s}\n", t / k, t / k >= 90 * cpus ? "true" : "false"
      }' > "$OUT_ABS/k6-generador.json"
  echo "[k6] generador: $(cat "$OUT_ABS/k6-generador.json")"
fi

# Crudo: se conserva por solicitud lo que no se puede derivar (latencia y código gRPC, respuestas
# no OK, excepciones, fallos de conexión) y los VUs por segundo; los totales quedan en el resumen.
if [[ -f "$OUT_ABS/k6-raw.csv" ]]; then
  if [[ "$CRUDO" == completo ]]; then
    gzip -f "$OUT_ABS/k6-raw.csv"
  else
    awk -F, 'NR == 1 { for (i = 1; i <= NF; i++) if ($i == "extra_tags") et = i; print; next }
      $1 == "grpc_req_duration" || $1 == "vus" || $1 == "grpc_excepciones" || $1 == "grpc_fallos_conexion" { print; next }
      $1 == "grpc_respuestas" && $et !~ /(^|&)codigo=OK(&|$)/ { print }' "$OUT_ABS/k6-raw.csv" \
      | gzip > "$OUT_ABS/k6-raw.csv.gz"
    rm "$OUT_ABS/k6-raw.csv"
  fi
fi

if [[ ! -s "$OUT_ABS/k6-summary.json" ]]; then
  [[ "$rc" == 125 ]] && echo "[k6] docker no pudo iniciar k6 (red $NETWORK o imagen); ver el error de arriba" >&2 \
    || echo "[k6] sin resumen (rc=$rc), ver k6.stderr" >&2
  exit 1
fi
if (( MESETA_S > 0 )) && ! grep -q '"alcanzo_objetivo": true' "$OUT_ABS/k6-summary.json"; then
  echo "[k6] no alcanzó ${MAX_VUS} VUs con meseta; resultados conservados en $OUT_ABS" >&2; exit 3
fi
exit 0
