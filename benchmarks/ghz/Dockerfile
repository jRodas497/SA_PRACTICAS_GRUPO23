# Imagen del generador de carga: ghz (version fija, compilado desde el tag oficial) + healthprobe
# (sonda grpc.health.v1 propia, ver probe/main.go). Se construye con contexto benchmarks/ghz:
#   docker build -t ticketera/loadgen:1.0.0 benchmarks/ghz
ARG GO_IMAGE=golang:1.23.4-alpine3.21
ARG RUN_IMAGE=alpine:3.21.0
FROM ${GO_IMAGE} AS build
ARG GHZ_VERSION=v0.120.0
ENV CGO_ENABLED=0
RUN go install github.com/bojand/ghz/cmd/ghz@${GHZ_VERSION}
WORKDIR /probe
COPY probe/ .
RUN go mod tidy && go build -trimpath -ldflags="-s -w" -o /go/bin/healthprobe .

FROM ${RUN_IMAGE}
LABEL org.opencontainers.image.title="ticketera-loadgen" org.opencontainers.image.version="1.0.0"
COPY --from=build /go/bin/ghz /go/bin/healthprobe /usr/local/bin/
# Se ejecuta con --user <uid>:<gid> del anfitrion para que los resultados no queden como root.
ENTRYPOINT ["ghz"]
