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

# El mismo filtro de docs/bootstrap.md, sección 8, más el certificate-key (64 caracteres hexadecimales).
# Antes quita los códigos de color de la terminal (cilium status los usa), que en Markdown se ven como basura.
filtrar() { sed -E 's/\x1b\[[0-9;]*m//g; s/[a-z0-9]{6}\.[a-z0-9]{16}/<token>/g; s/sha256:[0-9a-f]{64}/sha256:<hash>/g; s/\b[0-9a-f]{64}\b/<clave>/g'; }

# Cada archivo es Markdown: título, nodo y hora, y cada comando con su salida en un bloque de código.
# nuevo <archivo> <título>
nuevo() { printf '# %s\n\nTomada en %s, %s.\n' "$2" "$(hostname)" "$(date '+%F %T %Z')" > "$DESTINO/$1"; }
# Si la salida no terminó en salto de línea, el cierre del bloque quedaría pegado a la última línea
fin_de_linea() { [ -z "$(tail -c 1 "$1")" ] || echo >> "$1"; }
# correr <archivo> <comando...>: agrega el comando y su salida filtrada; cuenta una falla si el comando falla
correr() {
    local archivo=$DESTINO/$1; shift
    printf '\n```console\n$ %s\n' "$*" >> "$archivo"
    "$@" 2>&1 | filtrar >> "$archivo"
    local codigo=${PIPESTATUS[0]}
    fin_de_linea "$archivo"
    [ "$codigo" -eq 0 ] || { echo "(código de salida $codigo)" >> "$archivo"; FALLAS=$((FALLAS + 1)); }
    echo '```' >> "$archivo"
}

echo "== Versiones"
nuevo versiones.md "Versiones"
correr versiones.md grep PRETTY_NAME /etc/os-release
correr versiones.md uname -r
correr versiones.md kubeadm version -o short
correr versiones.md kubectl version
correr versiones.md kubelet --version
correr versiones.md containerd --version
correr versiones.md cilium version

echo "== Nodos, pods y Cilium"
nuevo nodos.md "Nodos y rango de pods de cada uno"
correr nodos.md kubectl get nodes -o wide
correr nodos.md kubectl get nodes -o custom-columns=NODO:.metadata.name,PODCIDR:.spec.podCIDR
nuevo pods.md "Pods de todo el clúster"
correr pods.md kubectl get pods -A -o wide
nuevo cilium.md "Estado de Cilium"
correr cilium.md cilium status

echo "== DNS desde un pod"
trap 'kubectl delete pod "$POD" --now --ignore-not-found >/dev/null 2>&1' EXIT
nuevo dns.md "DNS desde un pod"
correr dns.md kubectl run "$POD" --image=busybox:1.37 --restart=Never --command -- sleep 600
correr dns.md kubectl wait "pod/$POD" --for=condition=Ready --timeout=90s
correr dns.md kubectl get pod "$POD" -o wide
correr dns.md kubectl exec "$POD" -- nslookup kubernetes.default.svc.cluster.local

echo "== Componentes de cp"
MAPA=$DESTINO/mapa-cp.md
nuevo mapa-cp.md "Componentes de cp (scripts/mapa-componentes.sh)"
printf '\n```text\n' >> "$MAPA"
"$RAIZ/scripts/mapa-componentes.sh" 2>&1 | filtrar >> "$MAPA"
[ "${PIPESTATUS[0]}" -eq 0 ] || FALLAS=$((FALLAS + 1))
fin_de_linea "$MAPA"
echo '```' >> "$MAPA"
echo "$(grep -c '^PASA' "$MAPA") comprobaciones pasan en cp"
grep '^FALLA' "$MAPA"

echo
echo "Evidencia en $DESTINO"
echo "Falta la de worker1: allí correr scripts/mapa-componentes.sh mapa-worker1.md y copiar el archivo a esta carpeta"
if [ "$FALLAS" -ne 0 ]; then
    echo "Hubo $FALLAS fallas: revisar los archivos antes de subirlos" >&2
    exit 1
fi
