#!/usr/bin/env bash
# Construye las imágenes y levanta desde cero el clúster, Prometheus con Alertmanager y Grafana, Kafka, Jaeger, el Collector, Loki, Alloy y los servicios, en el orden correcto.
# Uso: scripts/levantar.sh   (repetirlo es seguro; necesita GRAFANA_ADMIN_PASSWORD, ver .env.example)
set -euo pipefail
aqui=$(dirname "$0")
"$aqui/instalar-metricas.sh" comprobar
"$aqui/construir-imagenes.sh"
"$aqui/crear-cluster.sh"
"$aqui/instalar-metricas.sh"
"$aqui/instalar-kafka.sh"
"$aqui/instalar-trazas.sh"
"$aqui/instalar-logs.sh"
"$aqui/desplegar-servicios.sh"
