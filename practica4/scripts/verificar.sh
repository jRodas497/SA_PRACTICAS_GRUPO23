#!/usr/bin/env bash
# Verifica el clúster y el primer despliegue, y guarda la salida cruda como evidencia.
# Solo lee: no corrige nada. Si algo falla, lo registra y termina con código 1.
#
# Uso (en el nodo cp, con el usuario que tiene kubectl):
#   ./scripts/verificar.sh <etiqueta> [--esperar SEGUNDOS]
#
#   <etiqueta>          nombre de la corrida: despliegue, antes-reinicio, despues-reinicio, drain, ...
#   --esperar SEGUNDOS  antes de verificar, espera hasta ese tiempo a que la API responda, los nodos
#                       estén Ready y el Deployment tenga sus réplicas listas (útil tras reiniciar).
#
# Variables opcionales:
#   NAMESPACE   (ticketera)   DEPLOY (ticketera-demo)   NODE_PORT (30080)
#   REPLICAS    réplicas esperadas (3)
#   PETICIONES  peticiones HTTP por IP de nodo (6)
#   NODE_IPS    IPs a probar separadas por espacio (por defecto, la InternalIP de cada nodo)
#   OUT_DIR     carpeta de salida (por defecto docs/evidencias/<etiqueta>-<fecha>)
set -uo pipefail

NAMESPACE="${NAMESPACE:-ticketera}"
DEPLOY="${DEPLOY:-ticketera-demo}"
NODE_PORT="${NODE_PORT:-30080}"
REPLICAS="${REPLICAS:-3}"
PETICIONES="${PETICIONES:-6}"
SELECTOR="app.kubernetes.io/name=${DEPLOY}"

DIR_P4="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

etiqueta=""
esperar=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --esperar) esperar="${2:?falta el número de segundos}"; shift 2 ;;
    -h|--help) sed -n '2,19p' "$0"; exit 0 ;;
    -*) echo "Opción desconocida: $1 (usa --help)" >&2; exit 2 ;;
    *) etiqueta="$1"; shift ;;
  esac
done
[[ -n "${etiqueta}" ]] || { echo "Falta la etiqueta. Ejemplo: ./scripts/verificar.sh antes-reinicio" >&2; exit 2; }
[[ "${etiqueta}" =~ ^[A-Za-z0-9._-]+$ ]] || { echo "La etiqueta solo admite letras, números, punto, guion y guion bajo." >&2; exit 2; }
[[ "${esperar}" =~ ^[0-9]+$ ]] || { echo "--esperar necesita un número de segundos." >&2; exit 2; }

command -v kubectl >/dev/null || { echo "kubectl no está instalado." >&2; exit 1; }
command -v curl >/dev/null || { echo "curl no está instalado." >&2; exit 1; }

OUT_DIR="${OUT_DIR:-${DIR_P4}/docs/evidencias/${etiqueta}-$(date +%Y%m%d-%H%M%S)}"
mkdir -p "${OUT_DIR}"
RESUMEN="${OUT_DIR}/resumen.md"
fallos=0

ahora() { date '+%Y-%m-%d %H:%M:%S %Z'; }

# Ejecuta un comando, muestra la salida y la guarda en <archivo> con el comando como encabezado.
capturar() {
  local archivo="$1"; shift
  {
    echo "\$ $*"
    "$@" 2>&1
    echo "(código de salida: $?)"
  } | tee "${OUT_DIR}/${archivo}"
  echo
}

resultado() {  # resultado <OK|FALLA> <descripción>
  printf -- '- **%s** %s\n' "$1" "$2" | tee -a "${RESUMEN}"
  [[ "$1" == "OK" ]] || fallos=$((fallos + 1))
}

nodos_no_ready() {
  kubectl get nodes --no-headers 2>/dev/null | awk '$2 != "Ready" {c++} END {print c+0}'
}

replicas_listas() {
  local n
  n="$(kubectl -n "${NAMESPACE}" get deployment "${DEPLOY}" -o jsonpath='{.status.readyReplicas}' 2>/dev/null)"
  echo "${n:-0}"
}

{
  echo "# Verificación: ${etiqueta}"
  echo
  echo "- Inicio: $(ahora)"
  echo "- Ejecutado en: $(hostname) por $(id -un)"
  echo "- Espera configurada: ${esperar} s"
  echo
} > "${RESUMEN}"

# 1. Espera opcional (tras un reinicio). Solo consulta; no reinicia ni corrige nada.
if [[ "${esperar}" -gt 0 ]]; then
  echo "== Esperando hasta ${esperar} s a la API, los nodos y las réplicas"
  inicio=$(date +%s); t_api=""; t_nodos=""; t_pods=""
  while :; do
    transcurrido=$(( $(date +%s) - inicio ))
    if [[ -z "${t_api}" ]] && kubectl get --raw='/readyz' >/dev/null 2>&1; then t_api="${transcurrido}"; fi
    if [[ -n "${t_api}" && -z "${t_nodos}" ]] && [[ "$(kubectl get nodes --no-headers 2>/dev/null | grep -c .)" -ge 2 ]] \
       && [[ "$(nodos_no_ready)" -eq 0 ]]; then t_nodos="${transcurrido}"; fi
    if [[ -n "${t_nodos}" && -z "${t_pods}" ]] && [[ "$(replicas_listas)" -ge "${REPLICAS}" ]]; then t_pods="${transcurrido}"; fi
    [[ -n "${t_pods}" ]] && break
    [[ "${transcurrido}" -ge "${esperar}" ]] && break
    printf '  %4ss  api=%s nodos=%s replicas=%s\n' "${transcurrido}" "${t_api:-no}" "${t_nodos:-no}" "${t_pods:-no}"
    sleep 5
  done
  {
    echo "## Tiempos de recuperación (desde que empezó este script)"
    echo
    echo "- API server respondiendo /readyz: ${t_api:+${t_api} s}${t_api:-no respondió}"
    echo "- Todos los nodos Ready: ${t_nodos:+${t_nodos} s}${t_nodos:-no llegaron}"
    echo "- ${REPLICAS} réplicas listas: ${t_pods:+${t_pods} s}${t_pods:-no llegaron}"
    echo
  } | tee -a "${RESUMEN}"
fi

# 2. Estado del clúster y del despliegue (salidas crudas).
echo "== Capturando estado"
capturar 00-version.txt kubectl version
capturar 01-nodos.txt kubectl get nodes -o wide
capturar 02-kube-system.txt kubectl -n kube-system get pods -o wide
capturar 03-despliegue.txt kubectl -n "${NAMESPACE}" get deployment,replicaset,pods -o wide
capturar 04-service.txt kubectl -n "${NAMESPACE}" get service "${DEPLOY}" -o wide
capturar 05-endpointslices.txt kubectl -n "${NAMESPACE}" get endpointslices \
  -l "kubernetes.io/service-name=${DEPLOY}" -o wide
capturar 06-taints.txt kubectl get nodes \
  -o custom-columns='NODO:.metadata.name,TAINTS:.spec.taints[*].key,UNSCHEDULABLE:.spec.unschedulable'

# 3. Comprobaciones.
echo "## Comprobaciones" >> "${RESUMEN}"
echo >> "${RESUMEN}"

total_nodos="$(kubectl get nodes --no-headers 2>/dev/null | grep -c .)"
if [[ "${total_nodos}" -ge 2 && "$(nodos_no_ready)" -eq 0 ]]; then
  resultado OK "${total_nodos} nodos, todos Ready"
else
  resultado FALLA "nodos: ${total_nodos} en total, $(nodos_no_ready) sin Ready (ver 01-nodos.txt)"
fi

listas="$(replicas_listas)"
if [[ "${listas}" -ge "${REPLICAS}" ]]; then
  resultado OK "Deployment ${DEPLOY}: ${listas}/${REPLICAS} réplicas listas"
else
  resultado FALLA "Deployment ${DEPLOY}: ${listas}/${REPLICAS} réplicas listas (ver 03-despliegue.txt)"
fi

reparto="$(kubectl -n "${NAMESPACE}" get pods -l "${SELECTOR}" --field-selector=status.phase=Running \
  -o jsonpath='{range .items[*]}{.spec.nodeName}{"\n"}{end}' 2>/dev/null | sort | uniq -c | awk '{printf "%s=%s ", $2, $1}')"
nodos_distintos="$(wc -w <<<"${reparto}")"
if [[ "${nodos_distintos}" -ge 2 ]]; then
  resultado OK "pods repartidos en ${nodos_distintos} nodos: ${reparto}"
else
  resultado FALLA "pods en menos de 2 nodos: ${reparto:-ninguno en Running}"
fi

# 4. Acceso HTTP por el NodePort de cada nodo.
if [[ -z "${NODE_IPS:-}" ]]; then
  NODE_IPS="$(kubectl get nodes \
    -o jsonpath='{range .items[*]}{.status.addresses[?(@.type=="InternalIP")].address}{" "}{end}' 2>/dev/null)"
fi

: > "${OUT_DIR}/07-http.txt"
for ip in ${NODE_IPS}; do
  ok=0
  for ((i = 1; i <= PETICIONES; i++)); do
    linea="$(date +%H:%M:%S)  GET http://${ip}:${NODE_PORT}/  ->  "
    if respuesta="$(curl -sS --max-time 5 "http://${ip}:${NODE_PORT}/" 2>&1)"; then
      ok=$((ok + 1)); linea+="${respuesta}"
    else
      linea+="ERROR ${respuesta}"
    fi
    echo "${linea}" | tee -a "${OUT_DIR}/07-http.txt"
  done
  if [[ "${ok}" -eq "${PETICIONES}" ]]; then
    resultado OK "NodePort ${ip}:${NODE_PORT}: ${ok}/${PETICIONES} respuestas (ver 07-http.txt)"
  else
    resultado FALLA "NodePort ${ip}:${NODE_PORT}: ${ok}/${PETICIONES} respuestas (ver 07-http.txt)"
  fi
done
[[ -n "${NODE_IPS// /}" ]] || resultado FALLA "no se obtuvieron IPs de nodo para probar el NodePort"

{
  echo
  echo "- Fin: $(ahora)"
  echo "- Resultado: $([[ ${fallos} -eq 0 ]] && echo 'todas las comprobaciones OK' || echo "${fallos} comprobación(es) con FALLA")"
} | tee -a "${RESUMEN}"

echo
echo "Evidencia guardada en: ${OUT_DIR}"
[[ "${fallos}" -eq 0 ]]
