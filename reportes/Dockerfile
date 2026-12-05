# compila el binario estático del servicio de reportes
FROM golang:1.24-alpine AS build
WORKDIR /src
COPY go.mod ./
RUN go mod download
COPY . .
RUN CGO_ENABLED=0 GOOS=linux go build -trimpath -ldflags="-s -w" -o /out/reportes ./cmd/reportes

# corre el binario en una imagen mínima con usuario sin privilegios y healthcheck propio
FROM gcr.io/distroless/static-debian12:nonroot
COPY --from=build /out/reportes /reportes
ENV REPORTES_HTTP_ADDRESS=0.0.0.0 \
    REPORTES_HTTP_PORT=18082
EXPOSE 18082
USER nonroot:nonroot
HEALTHCHECK --interval=10s --timeout=3s --start-period=5s --retries=3 \
    CMD ["/reportes", "-healthcheck"]
ENTRYPOINT ["/reportes"]
