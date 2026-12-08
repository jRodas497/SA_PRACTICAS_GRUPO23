# Etapa de compilación
FROM golang:1.26.11-trixie AS compilacion

# Compilador de Protocol Buffers
RUN apt-get update \
    && apt-get install -y --no-install-recommends protobuf-compiler \
    && rm -rf /var/lib/apt/lists/*

# Dependencias en una capa aparte para aprovechar la caché
WORKDIR /src/services/go
COPY services/go/go.mod services/go/go.sum ./
RUN go mod download

# Contrato y código fuente con la misma estructura del repositorio
COPY proto/ /src/proto/
COPY services/go/ ./

# Generación del código gRPC
RUN ./generar.sh

# Binario estático y sin símbolos
RUN CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o /out/servidor ./cmd/servidor

# Imagen final sin shell ni gestor de paquetes
FROM gcr.io/distroless/static-debian13:nonroot@sha256:8ce6dd87e9823c5b48dcfb2c8604714ccb351ce59607327bcc4957448da279b5

# Versión de la imagen
ARG VERSION=1.0.0
LABEL org.opencontainers.image.version="${VERSION}"

# Ejecutable y datos
COPY --from=compilacion /out/servidor /servidor
COPY data/eventos.json /data/eventos.json

# Ejecución sin privilegios
USER 65532:65532
EXPOSE 50051
ENTRYPOINT ["/servidor"]
