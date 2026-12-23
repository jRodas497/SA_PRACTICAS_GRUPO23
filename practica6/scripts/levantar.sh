#!/usr/bin/env bash
# Construye las imágenes y levanta desde cero el clúster, Kafka, Jaeger, el Collector, Loki, Alloy y los servicios, en el orden correcto.
# Uso: scripts/levantar.sh   (repetirlo es seguro)
set -euo pipefail
aqui=$(dirname "$0")
"$aqui/construir-imagenes.sh"
"$aqui/crear-cluster.sh"
"$aqui/instalar-kafka.sh"
"$aqui/instalar-trazas.sh"
"$aqui/instalar-logs.sh"
"$aqui/desplegar-servicios.sh"
