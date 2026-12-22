#!/usr/bin/env bash
# Mide si un servicio sigue respondiendo mientras se despliega o se revierte (T16). Crea un pod temporal en el
# namespace jenkins que llama al servicio por su Service, espera a que termine y cuenta las llamadas sin respuesta.
# Uso: scripts/demo/trafico.sh pagos|inventario staging|produccion [segundos]
# Deja cada llamada en docs/evidencias/demos/ y termina con código 1 si alguna falló.
set -euo pipefail
# shellcheck source=SCRIPTDIR/../lib/comun.sh
. "$(dirname "$0")/../lib/comun.sh"
requiere kubectl
exigir_contexto

servicio=${1:?uso: trafico.sh SERVICIO AMBIENTE [SEGUNDOS]}
ambiente=${2:?uso: trafico.sh SERVICIO AMBIENTE [SEGUNDOS]}
segundos=${3:-300}
case $servicio in
    pagos) salud=ticketera.v1.PagosService ;;
    inventario) salud=readiness ;;
    *) echo "Servicio desconocido: $servicio" >&2; exit 2 ;;
esac
case $ambiente in staging | produccion) ;; *) echo "Ambiente desconocido: $ambiente" >&2; exit 2 ;; esac

# La misma imagen de grpcurl del pod agente
imagen=$(grep -o 'fullstorydev/grpcurl:[^[:space:]]*' "$P5_DIR/ci/agente/pod-agente.yaml")
pod=trafico-$servicio-$(date +%H%M%S)
destino=$P5_DIR/docs/evidencias/demos
mkdir -p "$destino"
registro=$destino/trafico-$servicio-$ambiente-$(date -u +%Y%m%dT%H%M%SZ).log
trap 'kubectl -n jenkins delete pod "$pod" --ignore-not-found --wait=false >/dev/null' EXIT

echo "Tráfico hacia $servicio.$ambiente durante $segundos s (pod jenkins/$pod)"
kubectl -n jenkins run "$pod" --image="$imagen" --restart=Never \
    --env="HEALTH_PROTO=$(cat "$P5_DIR/ci/proto/health.proto")" \
    --command -- sh -c "$(cat "$P5_DIR/scripts/demo/llamadas.sh")" llamadas \
    "$servicio.$ambiente.svc.cluster.local:9090" "$salud" "$segundos" >/dev/null
kubectl -n jenkins wait --for=condition=Ready "pod/$pod" --timeout=120s >/dev/null
echo "En marcha: ya se puede lanzar el despliegue"
kubectl -n jenkins logs -f "$pod" >"$registro"

total=$(grep -c . "$registro" || true)
fallas=$(grep -c ' FALLA' "$registro" || true)
echo "$total llamadas, $((total - fallas)) respondidas, $fallas sin respuesta. Detalle: ${registro#"$P5_DIR"/}"
[ "$total" -gt 0 ] && [ "$fallas" -eq 0 ]
