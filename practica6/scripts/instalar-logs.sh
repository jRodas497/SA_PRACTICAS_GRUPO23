#!/usr/bin/env bash
# Instala Loki (monolítico) y Grafana Alloy con Helm en el namespace observability, y aplica los datasources y
# dashboards de Grafana (ConfigMaps que carga el sidecar de Grafana; si Grafana todavía no existe, los toma al arrancar).
#   scripts/instalar-logs.sh               instala o actualiza; también aplica los cambios de config.alloy
#   scripts/instalar-logs.sh desinstalar   quita Alloy, Loki y el ConfigMap de Alloy (el volumen de Loki queda)
set -euo pipefail
. "$(dirname "$0")/lib/comun.sh"
requiere kubectl helm
exigir_contexto

NS=observability
CHART_LOKI=7.7.0   # Loki 3.6.11
CHART_ALLOY=1.17.0 # Alloy 1.23.0
REPO=https://grafana.github.io/helm-charts

if [ "${1:-}" = desinstalar ]; then
    helm uninstall alloy -n "$NS" --ignore-not-found
    helm uninstall loki -n "$NS" --ignore-not-found
    kubectl -n "$NS" delete configmap alloy-config --ignore-not-found
    exit 0
fi

echo "== Loki (chart $CHART_LOKI)"
helm upgrade --install loki loki --repo "$REPO" --version "$CHART_LOKI" -n "$NS" --create-namespace \
    -f "$P6_DIR/observabilidad/loki/values.yaml" --wait --timeout 10m

echo "== Alloy (chart $CHART_ALLOY)"
# La configuración va en su propio ConfigMap: el chart pasaría por tpl de Helm las plantillas de Alloy. El sidecar
# del chart recarga Alloy cuando cambia
kubectl -n "$NS" create configmap alloy-config --from-file=config.alloy="$P6_DIR/observabilidad/alloy/config.alloy" \
    --dry-run=client -o yaml | kubectl apply -f -
helm upgrade --install alloy alloy --repo "$REPO" --version "$CHART_ALLOY" -n "$NS" \
    -f "$P6_DIR/observabilidad/alloy/values.yaml" --wait --timeout 5m

echo "== Datasources y dashboards de Grafana"
kubectl apply -k "$P6_DIR/observabilidad/grafana"

kubectl -n "$NS" get pods -l 'app.kubernetes.io/name in (loki, alloy)'
