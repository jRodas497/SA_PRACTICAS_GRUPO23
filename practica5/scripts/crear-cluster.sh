#!/usr/bin/env bash
# Crea el clúster kind de la práctica 5 con sus namespaces y el RBAC de despliegue (T07, T08). Es idempotente:
# si el clúster ya existe lo arranca cuando está detenido y vuelve a aplicar namespaces y RBAC.
# Uso: scripts/crear-cluster.sh
# El kubeconfig queda en ~/.kube/ticketera-p5.yaml (o en $KUBECONFIG_P5); ~/.kube/config no se toca.
set -euo pipefail
# shellcheck source=SCRIPTDIR/lib/comun.sh
. "$(dirname "$0")/lib/comun.sh"
requiere docker kind kubectl

disponible=$(awk '/^MemAvailable:/ {print int($2 / 1024)}' /proc/meminfo)
if [ "$disponible" -lt 8192 ]; then
    echo "Aviso: hay $disponible MiB libres; el enunciado recomienda 8 GB para Jenkins, el agente y los dos ambientes" >&2
fi

nodo=$P5_CLUSTER-control-plane
if grep -qx "$P5_CLUSTER" < <(kind get clusters 2>/dev/null); then
    if [ "$(docker inspect -f '{{.State.Running}}' "$nodo")" != true ]; then
        echo "Arrancando el nodo detenido $nodo"
        docker start "$nodo" >/dev/null
    fi
    kind export kubeconfig --name "$P5_CLUSTER" --kubeconfig "$KUBECONFIG"
else
    mkdir -p "$(dirname "$KUBECONFIG")"
    kind create cluster --config "$P5_DIR/infra/kind.yaml" --kubeconfig "$KUBECONFIG" --wait 180s
fi
exigir_contexto

# Tras un docker start la API tarda unos segundos en responder
for _ in $(seq 60); do
    kubectl get --raw /readyz >/dev/null 2>&1 && break
    sleep 2
done
kubectl wait --for=condition=Ready node --all --timeout=180s

kubectl apply -f "$P5_DIR/infra/namespaces.yaml"
kubectl apply -f "$P5_DIR/infra/rbac/despliegue.yaml"
kubectl get nodes -o wide
kubectl get namespaces -l ticketera.io/practica=p5
echo "Listo. En esta terminal: export KUBECONFIG=$KUBECONFIG"
