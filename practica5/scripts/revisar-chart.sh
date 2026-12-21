#!/usr/bin/env bash
# Calidad de los charts sin clúster (T09, T10): helm lint y helm template de cada servicio en cada ambiente,
# comprobaciones de lo que pide el enunciado y validación con kubeconform si está instalado.
# Uso: scripts/revisar-chart.sh [TAG]
#   TAG es el hash corto del commit; sin él se usa uno de prueba. Sale con 1 a la primera falla.
set -euo pipefail
# shellcheck source=SCRIPTDIR/lib/comun.sh
. "$(dirname "$0")/lib/comun.sh"
requiere helm grep

TAG=${1:-a1b2c3d}
CHART=$P5_DIR/helm/ticketera-servicio
salida=$(mktemp -d)
trap 'rm -rf "$salida"' EXIT

# exige ARCHIVO PATRÓN DESCRIPCIÓN: el manifiesto generado debe contener el patrón
exige() {
    if ! grep -Eq "$2" "$1"; then
        echo "FALLA  $(basename "$1"): falta $3" >&2
        exit 1
    fi
}

for servicio in inventario pagos; do
    for ambiente in staging produccion; do
        args=(-f "$P5_DIR/helm/valores/$servicio/comun.yaml"
            -f "$P5_DIR/helm/valores/$servicio/values-$ambiente.yaml"
            --set-string "imagen.tag=$TAG")
        helm lint --strict "$CHART" "${args[@]}" >/dev/null
        archivo=$salida/$servicio-$ambiente.yaml
        helm template "$servicio" "$CHART" -n "$ambiente" "${args[@]}" >"$archivo"
        exige "$archivo" "image: .+:$TAG\$" "la imagen con el tag $TAG"
        exige "$archivo" 'maxUnavailable: 0$' "RollingUpdate con maxUnavailable 0"
        exige "$archivo" 'readinessProbe:' "la readiness"
        exige "$archivo" 'livenessProbe:' "la liveness"
        exige "$archivo" 'limits:' "requests y limits"
        exige "$archivo" 'kind: ConfigMap' "el ConfigMap"
        exige "$archivo" 'secretKeyRef:' "la referencia al Secret"
        echo "PASA   $servicio en $ambiente: lint y template"
    done
done

helm lint --strict "$P5_DIR/helm/base-datos" >/dev/null
helm template base-datos "$P5_DIR/helm/base-datos" -n staging >"$salida/base-datos.yaml"
echo "PASA   base-datos: lint y template"

# Lo que el chart debe rechazar
base=(-f "$P5_DIR/helm/valores/pagos/comun.yaml" -f "$P5_DIR/helm/valores/pagos/values-staging.yaml")
if helm template pagos "$CHART" "${base[@]}" --set-string imagen.tag=latest >/dev/null 2>&1; then
    echo "FALLA  el chart aceptó el tag latest" >&2
    exit 1
fi
if helm template pagos "$CHART" "${base[@]}" --set imagen.tag=1234567 >/dev/null 2>&1; then
    echo "FALLA  el chart aceptó un tag numérico pasado con --set" >&2
    exit 1
fi
if helm template pagos "$CHART" "${base[@]}" >/dev/null 2>&1; then
    echo "FALLA  el chart aceptó un despliegue sin tag" >&2
    exit 1
fi
echo "PASA   rechaza latest, un tag sin --set-string y la falta de tag"

if command -v kubeconform >/dev/null; then
    kubeconform -strict -summary "$salida"/*.yaml
fi
