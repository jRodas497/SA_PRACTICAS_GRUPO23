# Contexto de build: RAIZ del repositorio (necesita proto/ compartido).
#   docker build -f services/java/Dockerfile -t ticketera/eventos-java:1.0.0 .
#   docker build -f services/java/Dockerfile --target test .     # ejecuta las pruebas
# El dataset no se copia: se monta en /data/eventos.json (igual que .NET).
ARG BUILD_IMAGE=maven:3.9.16-eclipse-temurin-21-noble
# Distroless Java 21 (Temurin 21.0.10): JVM sin shell ni gestor de paquetes, usuario 65532.
ARG RUNTIME_IMAGE=gcr.io/distroless/java21-debian12:nonroot@sha256:7e37784d94dccbf5ccb195c73b295f5ad00cd266512dfbac12eb9c3c28f8077d

FROM ${BUILD_IMAGE} AS build
WORKDIR /repo/services/java
COPY proto/ /repo/proto/
COPY services/java/pom.xml ./
COPY services/java/src/ src/
# La cache de ~/.m2 solo acelera builds repetidos; no entra en la imagen final.
RUN --mount=type=cache,target=/root/.m2 mvn -B -q -DskipTests package \
 && java -Djarmode=tools -jar target/eventos-java.jar extract --destination /app

FROM build AS test
COPY data/ /repo/data/
RUN --mount=type=cache,target=/root/.m2 mvn -B -q test

# Imagen final: solo el JAR extraido (app + lib/), sin Maven, JDK ni codigo fuente.
FROM ${RUNTIME_IMAGE} AS final
ARG VERSION=1.0.0
LABEL org.opencontainers.image.title="ticketera-eventos-java" \
      org.opencontainers.image.version="${VERSION}"
WORKDIR /app
COPY --from=build /app/ ./
# JVM con 1 vCPU / 512 MB: SerialGC (el que la JVM elige sola con <2 CPU) fijado para no
# depender de la ergonomia; heap maximo 60 % del limite y el resto para metaspace, hilos,
# code cache y buffers directos de Netty. Ante OOM el proceso termina en vez de degradarse.
ENV GRPC_PORT=50051 \
    EVENTOS_PATH=/data/eventos.json \
    JAVA_TOOL_OPTIONS="-XX:+UseSerialGC -XX:MaxRAMPercentage=60 -XX:+ExitOnOutOfMemoryError"
EXPOSE 50051
USER 65532:65532
ENTRYPOINT ["/usr/bin/java", "-jar", "/app/eventos-java.jar"]
