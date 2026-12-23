#!/usr/bin/env bash
# Instala Jaeger y el Collector de OpenTelemetry con Helm en el namespace observability. También sirve para
# restaurarlos: vuelve a los values del repositorio.
# Uso: scripts/instalar-trazas.sh   (repetirlo es seguro)
set -euo pipefail
. "$(dirname "$0")/lib/comun.sh"
requiere kubectl helm
exigir_contexto

helm upgrade --install jaeger jaeger --repo https://jaegertracing.github.io/helm-charts \
    --version "$CHART_JAEGER" -n observability -f "$P6_DIR/infra/helm/jaeger-values.yaml" --wait --timeout 5m
helm upgrade --install otel-collector opentelemetry-collector \
    --repo https://open-telemetry.github.io/opentelemetry-helm-charts \
    --version "$CHART_COLLECTOR" -n observability -f "$P6_DIR/infra/helm/otel-collector-values.yaml" --wait --timeout 5m
aplicar_monitores
kubectl -n observability get pods
