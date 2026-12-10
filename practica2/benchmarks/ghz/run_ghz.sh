#!/usr/bin/env bash
# Escenario de carga constante con ghz: N solicitudes CONCURRENTES (no RPS) durante D segundos.
# Calentamiento (WARMUP_S) en una corrida aparte cuya salida se guarda como warmup.json, nunca se mide.
#
# Uso:  benchmarks/ghz/run_ghz.sh <rpc: obtener|listar> <dir_salida>
# Variables (todas con valor por defecto):
#   TARGET=eventos:50051   endpoint (alias DNS en la red de Compose)
#   NETWORK=ticketera-net  red docker donde corre el generador
#   CONCURRENCY=100  DURATION_S=60  WARMUP_S=30  CONNECTIONS=10  TIMEOUT_S=5
#   LOADGEN_CONTAINER=     si se define, usa "docker exec" en ese contenedor persistente
#                          (montajes: /proto, /payloads, /results); si no, "docker run --rm".
#   GHZ_IMAGE=ticketera/loadgen:1.0.0
# Salida: <dir_salida>/ghz.json (crudo, ghz -O json), warmup.json, ghz-params.env, ghz.stderr
#         (scripts/benchmark.sh comprime despues ghz.json y warmup.json a .json.gz)
# Notas de semantica (ghz 0.120): -c = workers concurrentes, -z = duracion, -r 0 = sin limite de RPS,
# --connections = conexiones gRPC compartidas, -t = timeout por llamada (duracion con unidad, p. ej. 5s).
set -euo pipefail

RPC="${1:?uso: run_ghz.sh <obtener|listar> <dir_salida>}"
OUT="${2:?uso: run_ghz.sh <obtener|listar> <dir_salida>}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

TARGET="${TARGET:-eventos:50051}"
NETWORK="${NETWORK:-ticketera-net}"
CONCURRENCY="${CONCURRENCY:-100}"
DURATION_S="${DURATION_S:-60}"
WARMUP_S="${WARMUP_S:-30}"
CONNECTIONS="${CONNECTIONS:-10}"
TIMEOUT_S="${TIMEOUT_S:-5}"
GHZ_IMAGE="${GHZ_IMAGE:-ticketera/loadgen:1.0.0}"
LOADGEN_CONTAINER="${LOADGEN_CONTAINER:-}"

case "$RPC" in
  obtener) CALL="ticketera.v1.EventoService/ObtenerEvento"; PAYLOAD="obtener.json" ;;
  listar)  CALL="ticketera.v1.EventoService/ListarEventos"; PAYLOAD="listar.json" ;;
  *) echo "RPC invalido: $RPC" >&2; exit 2 ;;
esac

mkdir -p "$OUT"
OUT_ABS="$(cd "$OUT" && pwd)"

# Rutas dentro del contenedor generador.
if [[ -n "$LOADGEN_CONTAINER" ]]; then
  RESULTS_ROOT="${RESULTS_ROOT:?con LOADGEN_CONTAINER defina RESULTS_ROOT (ruta del anfitrion montada en /results)}"
  C_OUT="/results/${OUT_ABS#"$RESULTS_ROOT"/}"
  runner() { docker exec "$LOADGEN_CONTAINER" ghz "$@"; }
else
  C_OUT="/out"
  runner() {
    docker run --rm --network "$NETWORK" --user "$(id -u):$(id -g)" \
      -v "$ROOT/proto:/proto:ro" -v "$ROOT/benchmarks/ghz/payloads:/payloads:ro" -v "$OUT_ABS:/out" \
      "$GHZ_IMAGE" "$@"
  }
fi

common=( --insecure --proto /proto/evento.proto --import-paths /proto --call "$CALL"
         -D "/payloads/$PAYLOAD" -c "$CONCURRENCY" -r 0 --connections "$CONNECTIONS"
         -t "${TIMEOUT_S}s" "$TARGET" )

cat > "$OUT_ABS/ghz-params.env" <<PARAMS
TARGET=$TARGET
CALL=$CALL
PAYLOAD=benchmarks/ghz/payloads/$PAYLOAD
CONCURRENCY=$CONCURRENCY
DURATION_S=$DURATION_S
WARMUP_S=$WARMUP_S
CONNECTIONS=$CONNECTIONS
TIMEOUT_S=$TIMEOUT_S
RATE_LIMIT=0 (sin limite)
GHZ_IMAGE=$GHZ_IMAGE
PARAMS

# Calentamiento (no se mide). ghz devuelve !=0 si hay errores de conexion; no abortar por el.
echo "[ghz] calentamiento ${WARMUP_S}s ($CALL)"
date -u +%FT%TZ > "$OUT_ABS/warmup.start"
runner "${common[@]}" -z "${WARMUP_S}s" -O json -o "$C_OUT/warmup.json" 2> "$OUT_ABS/warmup.stderr" || true
date -u +%FT%TZ > "$OUT_ABS/warmup.end"

echo "[ghz] medicion ${DURATION_S}s, c=${CONCURRENCY} ($CALL)"
date -u +%FT%TZ > "$OUT_ABS/measure.start"
rc=0
runner "${common[@]}" -z "${DURATION_S}s" -O json -o "$C_OUT/ghz.json" 2> "$OUT_ABS/ghz.stderr" || rc=$?
date -u +%FT%TZ > "$OUT_ABS/measure.end"
echo "$rc" > "$OUT_ABS/ghz.exitcode"
[[ -s "$OUT_ABS/ghz.json" ]] || { echo "[ghz] sin salida JSON (rc=$rc), ver ghz.stderr" >&2; exit 1; }
exit 0
