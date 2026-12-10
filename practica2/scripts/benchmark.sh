#!/usr/bin/env bash
# Orquestador de la bateria de benchmarks (Practica 2). Ver docs/metodologia.md.
#
#   scripts/benchmark.sh [opciones] [check|build|run|all]     (por defecto: all)
#
# Opciones:
#   --mode official|pilot      official: 30 s calentamiento, 60 s medicion, 3 repeticiones -> results/raw
#                              pilot:    5 s / 10 s / 1 repeticion (solo humo)            -> results/pilot/raw
#   --langs "go rust dotnet java"     --rpcs "obtener listar"     --scenarios "constant flash"
#   --reps N                   sobreescribe repeticiones
#   --skip-build               no construye imagenes (deben existir)
# Variables: LOADGEN_CPUS (8), IDLE_S, CONCURRENCY (100), CONNECTIONS (10), TIMEOUT_S (5),
#            RAMP_S (60, k6), STARTUP_TIMEOUT_S (120), PROBE_INTERVAL_S (0.1)
#
# Garantias: un solo servicio activo a la vez; nunca se sobrescribe un run previo (los reintentos
# crean run-N-retry-K); los intentos fallidos se conservan con status=FAILED; el cleanup solo toca
# recursos del proyecto compose "ticketera-p2" y el contenedor ticketera-loadgen.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

MODE=official; LANGS="go rust dotnet java"; RPCS="obtener listar"; SCENARIOS="constant flash"
REPS=""; SKIP_BUILD=0; ACTION=all
while [[ $# -gt 0 ]]; do
  case "$1" in
    --mode) MODE="$2"; shift 2 ;;
    --langs) LANGS="$2"; shift 2 ;;
    --rpcs) RPCS="$2"; shift 2 ;;
    --scenarios) SCENARIOS="$2"; shift 2 ;;
    --reps) REPS="$2"; shift 2 ;;
    --skip-build) SKIP_BUILD=1; shift ;;
    check|build|run|all) ACTION="$1"; shift ;;
    -h|--help) sed -n 2,19p "$0"; exit 0 ;;
    *) echo "argumento desconocido: $1" >&2; exit 2 ;;
  esac
done

case "$MODE" in
  official) WARMUP_S=30; DURATION_S=60; REPS="${REPS:-3}"; IDLE_S="${IDLE_S:-15}"; RES_ROOT="$ROOT/results/raw" ;;
  pilot)    WARMUP_S=5;  DURATION_S=10; REPS="${REPS:-1}"; IDLE_S="${IDLE_S:-5}";  RES_ROOT="$ROOT/results/pilot/raw" ;;
  *) echo "--mode debe ser official|pilot" >&2; exit 2 ;;
esac
RAMP_S="${RAMP_S:-60}"
CONCURRENCY="${CONCURRENCY:-100}"; CONNECTIONS="${CONNECTIONS:-10}"; TIMEOUT_S="${TIMEOUT_S:-5}"
LOADGEN_CPUS="${LOADGEN_CPUS:-8}"
STARTUP_TIMEOUT_S="${STARTUP_TIMEOUT_S:-120}"; PROBE_INTERVAL_S="${PROBE_INTERVAL_S:-0.1}"
LOADGEN_IMAGE="${LOADGEN_IMAGE:-ticketera/loadgen:1.0.0}"
LOADGEN=ticketera-loadgen; NETWORK=ticketera-net; PORT=50051
IMAGE_TAG=1.0.0
COMPOSE=(docker compose -f "$ROOT/docker-compose.yml")
ALL_PROFILES=(--profile go --profile rust --profile dotnet --profile java)

log() { echo "[$(date -u +%T)] $*"; }
die() { echo "ERROR: $*" >&2; exit 1; }
mono() { awk '{print $1}' /proc/uptime; }   # CLOCK_BOOTTIME del kernel, monotonico (resolucion 10 ms)

cleanup() {
  log "cleanup (solo recursos del proyecto ticketera-p2)"
  [[ -n "${STATS_CSV:-}" ]] && stop_collector 2>/dev/null
  docker rm -f "$LOADGEN" >/dev/null 2>&1
  "${COMPOSE[@]}" "${ALL_PROFILES[@]}" down >/dev/null 2>&1   # sin -v: no se borran volumenes
}
trap 'log "interrumpido"; exit 130' INT TERM

# ---------------------------------------------------------------- verificacion de entorno
do_check() {
  for t in docker python3 awk; do command -v "$t" >/dev/null || die "falta $t"; done
  docker compose version >/dev/null 2>&1 || die "falta docker compose v2"
  docker info >/dev/null 2>&1 || die "el demonio docker no responde"
  local cpus mem; cpus="$(nproc)"; mem="$(awk '/MemTotal/{printf "%d", $2/1024}' /proc/meminfo)"
  log "hardware: ${cpus} CPU, ${mem} MB RAM; docker $(docker version -f '{{.Server.Version}}')"
  awk -v c="$cpus" -v g="$LOADGEN_CPUS" 'BEGIN{exit !(c >= g + 1)}' \
    || log "AVISO: ${cpus} CPU; servicio (1) + generador (${LOADGEN_CPUS}) competiran por nucleos"
  (( mem >= 3000 )) || log "AVISO: <3 GB RAM; riesgo de memoria insuficiente"
  [[ -f data/eventos.json.sha256 ]] && (cd data && sha256sum -c eventos.json.sha256 >/dev/null) || die "hash de data/eventos.json no coincide"
  log "dataset: $(cut -d' ' -f1 data/eventos.json.sha256)"
  if [[ -n "$(docker ps -q --filter label=com.docker.compose.project=ticketera-p2 | head -1)" ]]; then
    log "AVISO: hay contenedores del proyecto ticketera-p2 activos; se detendran al iniciar cada corrida"
  fi
}

# ---------------------------------------------------------------- construccion
do_build() {
  log "construyendo generador de carga ($LOADGEN_IMAGE)"
  docker build -t "$LOADGEN_IMAGE" benchmarks/ghz || die "fallo build del generador"
  for l in $LANGS; do
    if [[ ! -f "services/$l/Dockerfile" ]]; then log "AVISO: services/$l/Dockerfile no existe; $l se omitira"; continue; fi
    log "construyendo $l"
    "${COMPOSE[@]}" --profile "$l" build "$l" || log "AVISO: fallo build de $l"
  done
}

# ---------------------------------------------------------------- recolector de metricas
STATS_CSV=""
start_collector() {   # $1=dir de la corrida  $2=contenedor del servicio
  STATS_CSV="$1/stats.csv"
  if [[ -x benchmarks/metrics/collect.sh ]]; then
    COLLECTOR=collect.sh; benchmarks/metrics/collect.sh start "$1" "$2" "$LOADGEN"
  else
    COLLECTOR=docker-stats-fallback; scripts/lib/stats_fallback.sh start "$STATS_CSV" "$2" "$LOADGEN"
  fi
}
stop_collector() {
  [[ -z "$STATS_CSV" ]] && return 0
  if [[ "${COLLECTOR:-}" == collect.sh ]]; then benchmarks/metrics/collect.sh stop "$(dirname "$STATS_CSV")"
  else scripts/lib/stats_fallback.sh stop "$STATS_CSV"; fi
  STATS_CSV=""
}
phase() { echo "$1,$(date +%s.%N)" >> "$RUN_DIR/phases.csv"; }   # marcas de fase (epoch)

# ---------------------------------------------------------------- una corrida
next_run_dir() {   # no sobrescribe: run-N, o run-N-retry-K
  local base="$RES_ROOT/$1/$2/$3/run-$4" d k=0
  d="$base"
  while [[ -e "$d" ]]; do k=$((k+1)); d="$base-retry-$k"; done
  echo "$d"
}

probe_serving() { docker exec "$LOADGEN" healthprobe -addr "eventos:$PORT" -timeout 1s 2>/dev/null; }

run_one() {   # $1=lang $2=rpc $3=scenario $4=rep
  local lang="$1" rpc="$2" scen="$3" rep="$4" ctr="ticketera-$1"
  RUN_DIR="$(next_run_dir "$lang" "$rpc" "$scen" "$rep")"
  mkdir -p "$RUN_DIR"
  local run_id="${lang}-${rpc}-${scen}-r${rep}-$(date -u +%Y%m%dT%H%M%SZ)"
  local status=FAILED reason="" startup_s=""
  : > "$RUN_DIR/phases.csv"
  log "=== $run_id -> ${RUN_DIR#"$ROOT/"}"

  steps() {
    # 1. estado limpio: ningun servicio activo, red y contenedor creados (sin arrancar)
    docker rm -f "$LOADGEN" >/dev/null 2>&1
    "${COMPOSE[@]}" "${ALL_PROFILES[@]}" down >/dev/null 2>&1
    "${COMPOSE[@]}" --profile "$lang" create --force-recreate "$lang" || { reason="compose create"; return 1; }
    # 2. limites efectivos (no basta con escribirlos en el YAML)
    read -r nano mem swap < <(docker inspect -f '{{.HostConfig.NanoCpus}} {{.HostConfig.Memory}} {{.HostConfig.MemorySwap}}' "$ctr")
    if [[ "$nano" != 1000000000 || "$mem" != 536870912 ]]; then reason="limites efectivos incorrectos nano=$nano mem=$mem"; return 1; fi
    # 3. generador de carga persistente en la misma red, con limite propio
    docker run -d --name "$LOADGEN" --network "$NETWORK" --cpus "$LOADGEN_CPUS" --user "$(id -u):$(id -g)" \
      --entrypoint sleep -v "$ROOT/proto:/proto:ro" -v "$ROOT/benchmarks/ghz/payloads:/payloads:ro" \
      -v "$RES_ROOT:/results" "$LOADGEN_IMAGE" infinity >/dev/null || { reason="loadgen"; return 1; }
    # 4. recolector, arranque hasta SERVING (tiempo monotonico, sin build ni pull)
    start_collector "$RUN_DIR" "$ctr"; phase collector_start
    phase start_begin
    local t0 t1 deadline; t0="$(mono)"; deadline="$(awk -v t="$t0" -v d="$STARTUP_TIMEOUT_S" 'BEGIN{print t+d}')"
    docker start "$ctr" >/dev/null || { reason="docker start"; return 1; }
    until probe_serving > "$RUN_DIR/last_probe.txt"; do
      awk -v n="$(mono)" -v d="$deadline" 'BEGIN{exit !(n>d)}' && { reason="timeout esperando SERVING (${STARTUP_TIMEOUT_S}s)"; return 1; }
      sleep "$PROBE_INTERVAL_S"
    done
    t1="$(mono)"; phase serving
    startup_s="$(awk -v a="$t0" -v b="$t1" 'BEGIN{printf "%.3f", b-a}')"
    log "SERVING en ${startup_s}s"
    # 5. reposo
    phase idle_start; sleep "$IDLE_S"; phase idle_end
    # 6. calentamiento + medicion
    phase load_begin
    case "$scen" in
      constant)
        TARGET="eventos:$PORT" NETWORK="$NETWORK" LOADGEN_CONTAINER="$LOADGEN" RESULTS_ROOT="$RES_ROOT" \
          CONCURRENCY="$CONCURRENCY" DURATION_S="$DURATION_S" WARMUP_S="$WARMUP_S" CONNECTIONS="$CONNECTIONS" \
          TIMEOUT_S="$TIMEOUT_S" benchmarks/ghz/run_ghz.sh "$rpc" "$RUN_DIR" || { reason="ghz"; return 1; } ;;
      flash)
        if [[ -x benchmarks/k6/run_flash.sh ]]; then
          TARGET="eventos:$PORT" NETWORK="$NETWORK" RPC="$rpc" WARMUP_S="$WARMUP_S" RAMP_S="$RAMP_S" \
            MAX_VUS=500 LOADGEN_CPUS="$LOADGEN_CPUS" OUT_DIR="$RUN_DIR" benchmarks/k6/run_flash.sh || { reason="k6"; return 1; }
        else
          status=SKIPPED; reason="benchmarks/k6/run_flash.sh no existe (entrega de Juan José Rodas Mansilla)"; return 1
        fi ;;
    esac
    phase load_end
    status=OK
  }
  steps || { [[ "$status" == SKIPPED ]] || status=FAILED; }

  phase run_end
  stop_collector
  # Crudos de ghz comprimidos (sin perdida): sin comprimir rondan 90 MB cada uno. Se hace despues de
  # detener el recolector para no afectar ninguna ventana medida.
  for f in "$RUN_DIR/ghz.json" "$RUN_DIR/warmup.json"; do [[ -f "$f" ]] && gzip -n -9 "$f"; done
  docker logs "$ctr" > "$RUN_DIR/service.log" 2>&1
  "${COMPOSE[@]}" "${ALL_PROFILES[@]}" down >/dev/null 2>&1
  docker rm -f "$LOADGEN" >/dev/null 2>&1

  local dsha commit dirty img_id img_size
  dsha="$(cut -d' ' -f1 data/eventos.json.sha256)"
  commit="$(git rev-parse --short HEAD 2>/dev/null || echo n/a)"
  [[ -n "$(git status --porcelain 2>/dev/null)" ]] && dirty=true || dirty=false
  img_id="$(docker image inspect -f '{{.Id}}' "ticketera/eventos-$lang:$IMAGE_TAG" 2>/dev/null || echo n/a)"
  img_size="$(docker image inspect -f '{{.Size}}' "ticketera/eventos-$lang:$IMAGE_TAG" 2>/dev/null || echo 0)"
  python3 scripts/lib/manifest.py "$RUN_DIR/manifest.json" \
    "run_id=$run_id" "lang=$lang" "rpc=$rpc" "scenario=$scen" "json:rep=$rep" "mode=$MODE" \
    "status=$status" "reason=$reason" "date_utc=$(date -u +%FT%TZ)" \
    "json:startup_to_serving_s=${startup_s:-null}" "probe_interval_s=$PROBE_INTERVAL_S" "startup_timeout_s=$STARTUP_TIMEOUT_S" \
    "git_commit=$commit" "git_dirty=$dirty" "dataset_sha256=$dsha" \
    "image=ticketera/eventos-$lang:$IMAGE_TAG" "image_id=$img_id" "json:image_size_bytes=$img_size" \
    "json:limits={\"nano_cpus\":${nano:-0},\"memory_bytes\":${mem:-0},\"memory_swap_bytes\":${swap:-0}}" \
    "json:params={\"warmup_s\":$WARMUP_S,\"duration_s\":$DURATION_S,\"concurrency\":$CONCURRENCY,\"connections\":$CONNECTIONS,\"timeout_s\":$TIMEOUT_S,\"ramp_s\":$RAMP_S,\"idle_s\":$IDLE_S}" \
    "json:loadgen={\"image\":\"$LOADGEN_IMAGE\",\"cpus\":$LOADGEN_CPUS,\"location\":\"contenedor en la misma maquina y red ticketera-net\"}" \
    "collector=${COLLECTOR:-n/a}" \
    "host_cpus=$(nproc)" "host_mem_mb=$(awk '/MemTotal/{printf "%d", $2/1024}' /proc/meminfo)" \
    "host_cpu_model=$(awk -F: '/model name/{print $2; exit}' /proc/cpuinfo | sed 's/^ //')" \
    "host_kernel=$(uname -r)" "docker_version=$(docker version -f '{{.Server.Version}}' 2>/dev/null)" \
    "compose_version=$(docker compose version --short 2>/dev/null)"
  echo "$status" > "$RUN_DIR/status"
  log "resultado: $status ${reason:+($reason)}"
  [[ "$status" == OK ]]
}

# ---------------------------------------------------------------- bateria
do_run() {
  local n_ok=0 n_bad=0
  log "modo=$MODE reps=$REPS warmup=${WARMUP_S}s medicion=${DURATION_S}s langs=[$LANGS] rpcs=[$RPCS] escenarios=[$SCENARIOS]"
  [[ "$MODE" == pilot ]] && log "PILOTO: resultados en results/pilot, NO usar en el reporte"
  for lang in $LANGS; do
    if [[ ! -f "services/$lang/Dockerfile" ]] || ! docker image inspect "ticketera/eventos-$lang:$IMAGE_TAG" >/dev/null 2>&1; then
      log "AVISO: imagen ticketera/eventos-$lang:$IMAGE_TAG no disponible; se omite $lang"; continue
    fi
    for scen in $SCENARIOS; do for rpc in $RPCS; do for rep in $(seq 1 "$REPS"); do
      if run_one "$lang" "$rpc" "$scen" "$rep"; then n_ok=$((n_ok+1)); else n_bad=$((n_bad+1)); fi
    done; done; done
  done
  log "fin: $n_ok corridas OK, $n_bad no OK (ver status de cada run)"
}

case "$ACTION" in
  check) do_check ;;
  build) do_check; do_build ;;
  run)   do_check; trap cleanup EXIT; do_run ;;
  all)   do_check; [[ $SKIP_BUILD == 1 ]] || do_build; trap cleanup EXIT; do_run ;;
esac
