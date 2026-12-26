#!/usr/bin/env bash
# Instala Cilium con su CLI y los valores de kubeadm/cilium-values.yaml. Se ejecuta en cp, después de kubeadm init,
# con un usuario sin root que ya tenga ~/.kube/config. Se puede repetir: si Cilium ya está, aplica los valores de nuevo.
# Uso: scripts/instalar-cilium.sh
set -euo pipefail

CILIUM_VERSION=${CILIUM_VERSION:-1.20.5}
CILIUM_CLI_VERSION=${CILIUM_CLI_VERSION:-v0.20.3}
VALORES=$(cd "$(dirname "$0")/.." && pwd)/kubeadm/cilium-values.yaml

[ "$(id -u)" -ne 0 ] || { echo "Ejecutar sin sudo: usa el kubeconfig del usuario" >&2; exit 2; }
kubectl get --raw /readyz >/dev/null || { echo "El API server no responde: revisar kubeadm init y ~/.kube/config" >&2; exit 1; }

# Con ipam.mode=kubernetes, sin podCIDR en el nodo los agentes se quedan esperando.
# El controller-manager lo asigna unos segundos después del init: se espera hasta 60 s.
espera=0
until [ -n "$(kubectl get nodes -o jsonpath='{.items[*].spec.podCIDR}')" ]; do
    [ "$espera" -lt 60 ] || { echo "Los nodos no tienen podCIDR: falta podSubnet en kubeadm-config.yaml" >&2; exit 1; }
    sleep 2
    espera=$((espera + 2))
done

instalada=$(cilium version --client 2>/dev/null || true)
if [[ "$instalada" != *"cilium-cli: $CILIUM_CLI_VERSION "* ]]; then
    echo "== CLI de Cilium $CILIUM_CLI_VERSION"
    case $(uname -m) in x86_64) arq=amd64 ;; aarch64) arq=arm64 ;; *) echo "Arquitectura sin soporte" >&2; exit 1 ;; esac
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT
    archivo=cilium-linux-$arq.tar.gz
    url=https://github.com/cilium/cilium-cli/releases/download/$CILIUM_CLI_VERSION
    curl -fsSL --output-dir "$tmp" -O "$url/$archivo" -O "$url/$archivo.sha256sum"
    (cd "$tmp" && sha256sum --check "$archivo.sha256sum")
    sudo tar -xzf "$tmp/$archivo" -C /usr/local/bin cilium
fi

accion=install
if kubectl -n kube-system get daemonset cilium >/dev/null 2>&1; then accion=upgrade; fi
echo "== cilium $accion $CILIUM_VERSION"
cilium "$accion" --version "$CILIUM_VERSION" --values "$VALORES"
echo "== Esperando a Cilium (la primera vez descarga las imágenes)"
cilium status --wait --wait-duration 10m >/dev/null || { cilium status; exit 1; }
cilium status

echo "== Rango de pods por nodo"
kubectl get nodes -o custom-columns=NODO:.metadata.name,PODCIDR:.spec.podCIDR
