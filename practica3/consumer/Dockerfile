# Imagen del consumidor de pagos. Se construye desde practica3/ porque copia los .avsc de ../schemas, que
# siguen siendo la única fuente de los esquemas:
#   docker build -f consumer/Dockerfile -t ticketera/consumidor-pagos:dev .
# La imagen trae dos programas: /app/consumidor (el servicio) y /app/cobros (consulta el registro de cobros
# desde dentro del pod: kubectl exec deploy/consumidor-pagos -- /app/cobros resumen).
#
# Compilar las dependencias (franz-go, go-redis, hamba/avro, bbolt) necesita del orden de 1,5 GB de memoria
# libre en la máquina que construye.

# Etapa 1: compila binarios estáticos (sin cgo). Imágenes fijadas por digest: el build es repetible
FROM golang:1.27.5-trixie@sha256:0927a69e8e51ee2a7c8a9eebd81faf0dc9b363f3192a7e84f8c9b41635565f3c AS construccion
ENV CGO_ENABLED=0 GOTOOLCHAIN=local GOFLAGS=-trimpath
WORKDIR /fuente/consumer
# Primero solo los módulos: la capa de dependencias se reutiliza mientras go.mod y go.sum no cambien
COPY consumer/go.mod consumer/go.sum ./
RUN --mount=type=cache,target=/go/pkg/mod go mod download && go mod verify
COPY consumer/cmd/ cmd/
COPY consumer/internal/ internal/
# Las pruebas se corren con go test antes de construir; aquí no se compilan (Dockerfile.dockerignore deja
# fuera los *_test.go)
RUN --mount=type=cache,target=/go/pkg/mod \
    --mount=type=cache,target=/root/.cache/go-build \
    go build -ldflags="-s -w" -o /salida/ ./cmd/consumidor ./cmd/cobros

# Etapa 2: distroless estática, sin shell ni gestor de paquetes. Solo los binarios y los tres esquemas que
# usa el consumidor: el lector v1 de OrdenCreada y los esquemas de salida
FROM gcr.io/distroless/static-debian13:nonroot@sha256:8ce6dd87e9823c5b48dcfb2c8604714ccb351ce59607327bcc4957448da279b5
WORKDIR /app
COPY --from=construccion /salida/consumidor /salida/cobros /app/
COPY schemas/OrdenCreada-v1.avsc schemas/PagoProcesado.avsc schemas/OrdenDLQ.avsc /app/schemas/
# Usuario numérico sin privilegios (nonroot de distroless): Kubernetes puede comprobar runAsNonRoot. El
# Deployment (infra/apps/consumidor-pagos.yaml) puede fijar otro uid y su fsGroup para que /data sea escribible
USER 65532:65532
ENV ESQUEMAS_DIR=/app/schemas PAYMENT_LEDGER_PATH=/data/ledger.db HEALTH_PORT=8081
EXPOSE 8081
# Configuración solo por entorno: KAFKA_BOOTSTRAP_SERVERS, SCHEMA_REGISTRY_URL y REDIS_ADDR son obligatorias
ENTRYPOINT ["/app/consumidor"]
