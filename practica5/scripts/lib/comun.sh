# Funciones comunes de los scripts de la práctica 5. Se carga con: . "$(dirname "$0")/lib/comun.sh"
# shellcheck shell=bash

# Raíz de practica5; la usan los scripts que cargan este archivo
# shellcheck disable=SC2034
P5_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
P5_CLUSTER=ticketera-p5
# Kubeconfig propio de la práctica: los scripts nunca usan ~/.kube/config ni el clúster de otra práctica
export KUBECONFIG=${KUBECONFIG_P5:-$HOME/.kube/ticketera-p5.yaml}

# requiere HERRAMIENTA...: sale con 2 si falta alguna
requiere() {
    local herramienta
    for herramienta in "$@"; do
        command -v "$herramienta" >/dev/null || { echo "Falta $herramienta" >&2; exit 2; }
    done
}

# exigir_contexto: evita operar sobre otro clúster; el contexto debe ser el de kind de esta práctica
exigir_contexto() {
    local actual
    actual=$(kubectl config current-context 2>/dev/null || true)
    if [ "$actual" != "kind-$P5_CLUSTER" ]; then
        echo "El contexto es '$actual' y se esperaba kind-$P5_CLUSTER (KUBECONFIG=$KUBECONFIG)" >&2
        exit 2
    fi
}
