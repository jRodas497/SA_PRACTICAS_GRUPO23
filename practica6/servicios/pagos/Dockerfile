# Imagen de Pagos. Se construye desde practica6/ porque copia los .avsc de schemas/, la única fuente de los
# esquemas:
#   docker build -f servicios/pagos/Dockerfile -t ticketera/pagos:p6 .
# Trae tres programas: /app/consumidor (el servicio), /app/cobros (consulta el registro de cobros desde dentro
# del pod) y /app/emisor (publica compras sintéticas para las pruebas).
#
# Compilar con el clúster corriendo necesita cerca de 1 GB de memoria libre.

# Etapa 1: compila binarios estáticos (sin cgo). Imágenes fijadas por digest: el build es repetible
FROM golang:1.27.5-trixie@sha256:0927a69e8e51ee2a7c8a9eebd81faf0dc9b363f3192a7e84f8c9b41635565f3c AS construccion
# -p=2: dos paquetes a la vez, para no agotar la memoria con el clúster corriendo
ENV CGO_ENABLED=0 GOTOOLCHAIN=local GOFLAGS="-trimpath -p=2"
WORKDIR /fuente/servicios/pagos
# Primero solo los módulos: la capa de dependencias se reutiliza mientras go.mod y go.sum no cambien
COPY servicios/pagos/go.mod servicios/pagos/go.sum ./
RUN --mount=type=cache,target=/go/pkg/mod go mod download && go mod verify
COPY servicios/pagos/cmd/ cmd/
COPY servicios/pagos/internal/ internal/
# Las pruebas se corren con go test antes de construir; aquí no se compilan
RUN --mount=type=cache,target=/go/pkg/mod \
    --mount=type=cache,target=/root/.cache/go-build \
    go build -ldflags="-s -w" -o /salida/ ./cmd/consumidor ./cmd/cobros ./cmd/emisor
COPY schemas/ /salida/schemas/
# Lectura para cualquier usuario, aunque el repositorio se haya clonado con un umask restrictivo
RUN chmod -R a+rX /salida

# Etapa 2: distroless estática, sin shell ni gestor de paquetes
FROM gcr.io/distroless/static-debian13:nonroot@sha256:8ce6dd87e9823c5b48dcfb2c8604714ccb351ce59607327bcc4957448da279b5
WORKDIR /app
COPY --from=construccion /salida/ /app/
USER 65532:65532
ENV ESQUEMAS_DIR=/app/schemas PAYMENT_LEDGER_PATH=/data/ledger.db HEALTH_PORT=8081
EXPOSE 8081
# Configuración solo por entorno: KAFKA_BOOTSTRAP_SERVERS, SCHEMA_REGISTRY_URL y REDIS_ADDR son obligatorias
ENTRYPOINT ["/app/consumidor"]
