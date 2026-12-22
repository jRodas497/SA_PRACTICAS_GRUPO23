#!/usr/bin/env bash
# Crea el clúster kind de la práctica 6 y sus namespaces. Repetirlo es seguro: si el nodo existe, lo arranca.
# Uso: scripts/crear-cluster.sh
# El kubeconfig queda en ~/.kube/ticketera-p6.yaml (o en $KUBECONFIG_P6)
set -euo pipefail
. "$(dirname "$0")/lib/comun.sh"
requiere docker kind kubectl

disponible=$(awk '/^MemAvailable:/ {print int($2 / 1024)}' /proc/meminfo)
if [ "$disponible" -lt 6144 ]; then
    echo "Aviso: hay $disponible MiB libres; el stack completo necesita unos 6 GB (docs/trazas-e-infraestructura.md)" >&2
fi

if kind get clusters 2>/dev/null | grep -qx "$P6_CLUSTER"; then
    docker start "$P6_CLUSTER-control-plane" >/dev/null
    kind export kubeconfig --name "$P6_CLUSTER" --kubeconfig "$KUBECONFIG"
else
    mkdir -p "$(dirname "$KUBECONFIG")"
    kind create cluster --config "$P6_DIR/infra/kind.yaml" --kubeconfig "$KUBECONFIG" --wait 180s
fi
exigir_contexto

# Tras un docker start la API tarda unos segundos en responder
for _ in $(seq 60); do
    kubectl get --raw /readyz >/dev/null 2>&1 && break
    sleep 2
done
kubectl wait --for=condition=Ready node --all --timeout=180s
kubectl apply -f "$P6_DIR/infra/namespaces.yaml"
echo "Listo. En esta terminal: export KUBECONFIG=$KUBECONFIG"
