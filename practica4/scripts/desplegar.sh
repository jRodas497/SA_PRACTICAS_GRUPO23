#!/usr/bin/env bash
# Aplica el primer despliegue de la Práctica 4 (ticketera-demo) en el clúster kubeadm.
#
# Uso (en el nodo cp, como el usuario sin privilegios que tiene kubectl configurado):
#   ./scripts/desplegar.sh                 # retira el taint del cp, aplica y espera el rollout
#   ./scripts/desplegar.sh --mantener-taint  # aplica sin tocar el taint (para mostrar su efecto)
#
# Variables opcionales:
#   CP_NODE    nombre del nodo control plane (por defecto: cp)
#   NAMESPACE  namespace del despliegue (por defecto: ticketera)
#   TIMEOUT    espera máxima del rollout (por defecto: 180s)
#
# El script no inicializa ni repara el clúster: si algún nodo no está Ready, se detiene.
set -euo pipefail

CP_NODE="${CP_NODE:-cp}"
NAMESPACE="${NAMESPACE:-ticketera}"
TIMEOUT="${TIMEOUT:-180s}"
DEPLOY="ticketera-demo"
TAINT_KEY="node-role.kubernetes.io/control-plane"

DIR_P4="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MANIFESTS="${DIR_P4}/manifests"

retirar_taint=true
case "${1:-}" in
  "") ;;
  --mantener-taint) retirar_taint=false ;;
  -h|--help) sed -n '2,13p' "$0"; exit 0 ;;
  *) echo "Opción desconocida: $1 (usa --help)" >&2; exit 2 ;;
esac

paso() { printf '\n== %s\n' "$*"; }

if [[ "$(id -u)" -eq 0 ]]; then
  echo "Ejecuta este script con el usuario sin privilegios que tiene kubectl configurado, no como root." >&2
  exit 1
fi

command -v kubectl >/dev/null || { echo "kubectl no está instalado." >&2; exit 1; }

paso "Contexto y nodos"
kubectl config current-context
kubectl get nodes -o wide

no_ready="$(kubectl get nodes --no-headers | awk '$2 != "Ready" {print $1 " (" $2 ")"}')"
if [[ -n "${no_ready}" ]]; then
  echo "Hay nodos que no están Ready; corrige el clúster antes de desplegar:" >&2
  echo "${no_ready}" >&2
  exit 1
fi

kubectl get node "${CP_NODE}" >/dev/null 2>&1 || {
  echo "No existe el nodo '${CP_NODE}'. Indica el nombre correcto con CP_NODE=<nombre>." >&2
  exit 1
}

paso "Taint del control plane en ${CP_NODE}"
taints="$(kubectl get node "${CP_NODE}" -o jsonpath='{range .spec.taints[*]}{.key}={.value}:{.effect}{"\n"}{end}')"
echo "${taints:-(sin taints)}"

if ${retirar_taint}; then
  if grep -q "^${TAINT_KEY}=" <<<"${taints}"; then
    # Con este taint (efecto NoSchedule) el scheduler no coloca pods normales en el cp.
    # Al retirarlo, el cp se vuelve elegible y las réplicas pueden repartirse entre los dos nodos.
    # No afecta a los pods estáticos del control plane: esos los arranca el kubelet sin pasar por el scheduler.
    kubectl taint nodes "${CP_NODE}" "${TAINT_KEY}:NoSchedule-"
  else
    echo "El taint ${TAINT_KEY} ya no está en ${CP_NODE}; no hay nada que retirar."
  fi
else
  echo "Se mantiene el taint (--mantener-taint): las réplicas solo pueden ir a nodos sin ese taint."
fi

paso "Aplicando manifiestos"
kubectl apply -f "${MANIFESTS}/namespace.yaml"
kubectl apply -f "${MANIFESTS}/deployment.yaml" -f "${MANIFESTS}/service.yaml"

paso "Esperando el rollout (${TIMEOUT})"
if ! kubectl -n "${NAMESPACE}" rollout status "deployment/${DEPLOY}" --timeout="${TIMEOUT}"; then
  echo "El rollout no terminó a tiempo. Estado actual:" >&2
  kubectl -n "${NAMESPACE}" get pods -o wide >&2 || true
  kubectl -n "${NAMESPACE}" get events --sort-by=.lastTimestamp | tail -n 20 >&2 || true
  exit 1
fi

paso "Pods y nodos donde corren"
kubectl -n "${NAMESPACE}" get pods -l "app.kubernetes.io/name=${DEPLOY}" -o wide

nodos_con_pods="$(kubectl -n "${NAMESPACE}" get pods -l "app.kubernetes.io/name=${DEPLOY}" \
  -o jsonpath='{range .items[*]}{.spec.nodeName}{"\n"}{end}' | sort -u | grep -c . || true)"

if [[ "${nodos_con_pods}" -lt 2 ]] && ${retirar_taint}; then
  # Pasa si el Deployment ya existía con el taint puesto: las réplicas no se mueven solas
  # al quitarlo, hay que recrearlas para que el scheduler vuelva a repartirlas.
  paso "Las réplicas están en un solo nodo: rollout restart para repartirlas"
  kubectl -n "${NAMESPACE}" rollout restart "deployment/${DEPLOY}"
  kubectl -n "${NAMESPACE}" rollout status "deployment/${DEPLOY}" --timeout="${TIMEOUT}"
  kubectl -n "${NAMESPACE}" get pods -l "app.kubernetes.io/name=${DEPLOY}" -o wide
fi

paso "Service"
kubectl -n "${NAMESPACE}" get service "${DEPLOY}" -o wide

echo
echo "Listo. Comprueba la distribución y el acceso por las dos IPs con:"
echo "  ./scripts/verificar.sh despliegue"
