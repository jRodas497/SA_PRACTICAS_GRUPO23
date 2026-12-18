#!/usr/bin/env bash
# Guarda la evidencia del clúster (docs/bootstrap.md, sección 6) ya filtrada, sin tokens ni hashes.
# Se ejecuta en cp con el usuario sin root que tiene ~/.kube/config, cuando worker1 ya se unió.
# Crea un pod de prueba para el DNS y lo borra al terminar; no cambia nada más.
# Uso: scripts/evidencia-bootstrap.sh [directorio]     Códigos de salida: 0 todo bien, 1 algo falló.
set -uo pipefail

RAIZ=$(cd "$(dirname "$0")/.." && pwd)
DESTINO=${1:-$RAIZ/docs/evidencias/bootstrap}
POD=evidencia-dns-$$
FALLAS=0

[ "$(id -u)" -ne 0 ] || { echo "Ejecutar sin sudo: usa el kubeconfig del usuario" >&2; exit 2; }
kubectl get --raw /readyz >/dev/null 2>&1 || { echo "El API server no responde: revisar ~/.kube/config" >&2; exit 1; }
mkdir -p "$DESTINO"

# El mismo filtro de docs/bootstrap.md, sección 8, más el certificate-key (64 caracteres hexadecimales)
filtrar() { sed -E 's/[a-z0-9]{6}\.[a-z0-9]{16}/<token>/g; s/sha256:[0-9a-f]{64}/sha256:<hash>/g; s/\b[0-9a-f]{64}\b/<clave>/g'; }

nuevo() { echo "# $(hostname), $(date '+%F %T %Z')" > "$DESTINO/$1"; }
# correr <archivo> <comando...>: agrega el comando y su salida filtrada; cuenta una falla si el comando falla
correr() {
    local archivo=$1; shift
    { echo; echo "\$ $*"; } >> "$DESTINO/$archivo"
    "$@" 2>&1 | filtrar >> "$DESTINO/$archivo"
    local codigo=${PIPESTATUS[0]}
    [ "$codigo" -eq 0 ] || { echo "(código de salida $codigo)" >> "$DESTINO/$archivo"; FALLAS=$((FALLAS + 1)); }
}

echo "== Versiones"
nuevo versiones.txt
correr versiones.txt grep PRETTY_NAME /etc/os-release
correr versiones.txt uname -r
correr versiones.txt kubeadm version -o short
correr versiones.txt kubectl version
correr versiones.txt kubelet --version
correr versiones.txt containerd --version
correr versiones.txt cilium version

echo "== Nodos, pods y Cilium"
nuevo nodos.txt
correr nodos.txt kubectl get nodes -o wide
correr nodos.txt kubectl get nodes -o custom-columns=NODO:.metadata.name,PODCIDR:.spec.podCIDR
nuevo pods.txt
correr pods.txt kubectl get pods -A -o wide
nuevo cilium.txt
correr cilium.txt cilium status

echo "== DNS desde un pod"
trap 'kubectl delete pod "$POD" --now --ignore-not-found >/dev/null 2>&1' EXIT
nuevo dns.txt
correr dns.txt kubectl run "$POD" --image=busybox:1.37 --restart=Never --command -- sleep 600
correr dns.txt kubectl wait "pod/$POD" --for=condition=Ready --timeout=90s
correr dns.txt kubectl get pod "$POD" -o wide
correr dns.txt kubectl exec "$POD" -- nslookup kubernetes.default.svc.cluster.local

echo "== Componentes de cp"
"$RAIZ/scripts/mapa-componentes.sh" 2>&1 | filtrar > "$DESTINO/mapa-cp.txt"
[ "${PIPESTATUS[0]}" -eq 0 ] || FALLAS=$((FALLAS + 1))
echo "$(grep -c '^PASA' "$DESTINO/mapa-cp.txt") comprobaciones pasan en cp"
grep '^FALLA' "$DESTINO/mapa-cp.txt"

echo
echo "Evidencia en $DESTINO"
echo "Falta la de worker1: allí correr scripts/mapa-componentes.sh mapa-worker1.txt y copiar el archivo a esta carpeta"
if [ "$FALLAS" -ne 0 ]; then
    echo "Hubo $FALLAS fallas: revisar los archivos antes de subirlos" >&2
    exit 1
fi
