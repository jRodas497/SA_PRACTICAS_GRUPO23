#!/usr/bin/env bash
# Levanta Inventario con PostgreSQL y Jaeger en Docker, sin Kubernetes, para ver sus tres señales.
#   ./prueba-local.sh            arranca todo desde cero con la imagen $IMAGEN (no la construye)
#   ./prueba-local.sh limpiar    borra los contenedores y la red
# Variables opcionales: IMAGEN, FALLA_LATENCIA, FALLA_TASA_ERRORES, OTEL_EXPORTER_OTLP_ENDPOINT.
set -euo pipefail

IMAGEN=${IMAGEN:-ticketera/inventario:p6}
RED=p6-local
PG=p6-local-postgres
JAEGER=p6-local-jaeger
INV=p6-local-inventario

limpiar() {
  docker rm -f "$INV" "$PG" "$JAEGER" >/dev/null 2>&1 || true
  docker network rm "$RED" >/dev/null 2>&1 || true
}

if [[ "${1:-}" == "limpiar" ]]; then limpiar; exit 0; fi

limpiar
docker network create "$RED" >/dev/null

echo "== PostgreSQL y Jaeger"
docker run -d --name "$PG" --network "$RED" -m 256m \
  -e POSTGRES_USER=inventario -e POSTGRES_PASSWORD=inventario-local -e POSTGRES_DB=inventario \
  postgres:18.7-alpine >/dev/null
docker run -d --name "$JAEGER" --network "$RED" -m 384m -p 127.0.0.1:26686:16686 \
  jaegertracing/jaeger:2.20.0 >/dev/null
until docker exec "$PG" pg_isready -U inventario -d inventario >/dev/null 2>&1; do sleep 1; done
docker exec "$PG" psql -q -U inventario -d inventario -c "CREATE SCHEMA IF NOT EXISTS inventario"

BD=(--network "$RED" -e POSTGRES_HOST="$PG" -e POSTGRES_PUERTO=5432 -e POSTGRES_BASE=inventario
    -e POSTGRES_USUARIO=inventario -e POSTGRES_CONTRASENA=inventario-local
    -e TICKETERA_INVENTARIO_BD_TIEMPO_CONEXION_MS=10000)

echo "== Migrar y sembrar"
docker run --rm "${BD[@]}" -m 512m "$IMAGEN" migrar >/dev/null
docker run --rm "${BD[@]}" -m 512m "$IMAGEN" sembrar >/dev/null

echo "== Inventario"
docker run -d --name "$INV" "${BD[@]}" -m 640m \
  -p 127.0.0.1:29090:9090 -p 127.0.0.1:28081:8081 \
  -e SPRING_GRPC_SERVER_ADDRESS=0.0.0.0 \
  -e TICKETERA_SEGURIDAD_HABILITADA=false -e TICKETERA_EVENTOS_HABILITADO=false \
  -e OTEL_SERVICE_NAME=inventario \
  -e OTEL_EXPORTER_OTLP_ENDPOINT="${OTEL_EXPORTER_OTLP_ENDPOINT:-http://$JAEGER:4317}" \
  -e FALLA_LATENCIA="${FALLA_LATENCIA:-0s}" \
  -e FALLA_TASA_ERRORES="${FALLA_TASA_ERRORES:-0}" \
  "$IMAGEN" >/dev/null
for _ in $(seq 1 90); do
  curl -fs http://127.0.0.1:28081/actuator/prometheus >/dev/null 2>&1 && break
  sleep 1
done
curl -fs http://127.0.0.1:28081/actuator/prometheus >/dev/null
echo "Listo: gRPC 127.0.0.1:29090, métricas 127.0.0.1:28081/actuator/prometheus, Jaeger http://127.0.0.1:26686"
