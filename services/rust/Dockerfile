# Etapa de compilación
FROM rust:1.96.0-trixie AS compilacion

# Compilador de Protocol Buffers
RUN apt-get update \
    && apt-get install -y --no-install-recommends protobuf-compiler \
    && rm -rf /var/lib/apt/lists/*

# Contrato y código fuente con la misma estructura del repositorio
WORKDIR /src/services/rust
COPY proto/ /src/proto/
COPY services/rust/ ./

# Binario sin símbolos; las fechas se actualizan para que la caché no reutilice una compilación anterior
RUN --mount=type=cache,target=/usr/local/cargo/registry \
    --mount=type=cache,target=/src/services/rust/target \
    find /src/proto src build.rs -type f -exec touch {} + \
    && CARGO_PROFILE_RELEASE_STRIP=symbols cargo build --release --locked \
    && install -D target/release/servidor /out/servidor

# Imagen final sin shell ni gestor de paquetes
FROM gcr.io/distroless/cc-debian13:nonroot@sha256:46bae1955087b0be4992274c775bbc94896c664fad4a45c0ab0cbbb6d4cf47ea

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
