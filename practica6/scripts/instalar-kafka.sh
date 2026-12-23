#!/usr/bin/env bash
# Instala Strimzi con Helm y crea el broker, los tópicos y el Kafka Exporter que publica el lag de Pagos.
# Uso: scripts/instalar-kafka.sh   (repetirlo es seguro)
set -euo pipefail
. "$(dirname "$0")/lib/comun.sh"
requiere kubectl helm
exigir_contexto

helm upgrade --install strimzi oci://quay.io/strimzi-helm/strimzi-kafka-operator --version "$CHART_STRIMZI" \
    -n kafka -f "$P6_DIR/infra/helm/strimzi-values.yaml" --wait --timeout 10m
kubectl apply -f "$P6_DIR/infra/kafka/"
kubectl -n kafka wait --for=condition=Ready kafka/ticketera --timeout=600s
kubectl -n kafka wait --for=condition=Ready kafkatopic --all --timeout=120s
aplicar_monitores
kubectl -n kafka get pods
