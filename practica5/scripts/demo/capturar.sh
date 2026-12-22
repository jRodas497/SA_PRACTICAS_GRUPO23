#!/usr/bin/env bash
# Guarda el estado de un release como evidencia (T16): hora, commit, revisiones de Helm, imagen con su digest, pods y
# eventos. No lee Secrets ni imprime credenciales.
# Uso: scripts/demo/capturar.sh ETIQUETA pagos|inventario staging|produccion
#   ETIQUETA nombra el momento, por ejemplo 4-antes o 4-despues.
set -euo pipefail
# shellcheck source=SCRIPTDIR/../lib/comun.sh
. "$(dirname "$0")/../lib/comun.sh"
requiere kubectl helm git
exigir_contexto

etiqueta=${1:?uso: capturar.sh ETIQUETA SERVICIO AMBIENTE}
servicio=${2:?uso: capturar.sh ETIQUETA SERVICIO AMBIENTE}
ambiente=${3:?uso: capturar.sh ETIQUETA SERVICIO AMBIENTE}
[[ $etiqueta =~ ^[a-zA-Z0-9_-]+$ ]] || { echo "La etiqueta solo admite letras, números, - y _" >&2; exit 2; }
case $servicio in pagos | inventario) ;; *) echo "Servicio desconocido: $servicio" >&2; exit 2 ;; esac
case $ambiente in staging | produccion) ;; *) echo "Ambiente desconocido: $ambiente" >&2; exit 2 ;; esac

destino=$P5_DIR/docs/evidencias/demos
mkdir -p "$destino"
archivo=$destino/$etiqueta-$servicio-$ambiente.txt
selector="app.kubernetes.io/name=$servicio"
{
    echo "# $etiqueta: $servicio en $ambiente"
    echo "Hora (UTC): $(date -u '+%Y-%m-%d %H:%M:%S')"
    echo "Commit local: $(git -C "$P5_DIR" rev-parse --short=7 HEAD) ($(git -C "$P5_DIR" rev-parse --abbrev-ref HEAD))"
    echo
    echo "\$ helm history $servicio -n $ambiente"
    helm history "$servicio" -n "$ambiente"
    echo
    echo "\$ imagen del Deployment"
    kubectl -n "$ambiente" get deploy "$servicio" -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}'
    echo
    echo "\$ kubectl get pods -l $selector -n $ambiente"
    kubectl -n "$ambiente" get pods -l "$selector" -o wide
    echo
    echo "\$ últimos eventos de $ambiente"
    kubectl -n "$ambiente" get events --sort-by=.lastTimestamp | tail -n 15
} | tee "$archivo"
echo "Guardado en ${archivo#"$P5_DIR"/}"
