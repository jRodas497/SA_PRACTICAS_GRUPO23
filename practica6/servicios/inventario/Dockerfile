# Imagen del servicio de Inventario. Se construye desde practica6/, como las demás (scripts/construir-imagenes.sh):
#   docker build -f servicios/inventario/Dockerfile -t ticketera/inventario:p6 .

# Compilación del servicio y de sus módulos, extracción del jar en capas y permisos de lectura para cualquier usuario
FROM eclipse-temurin:21.0.13.1_2-jdk-noble AS compilacion
WORKDIR /fuente
COPY servicios/inventario/ ./
RUN --mount=type=cache,target=/root/.m2 ./mvnw -B -q -DskipTests -pl servicio -am package \
    && java -Djarmode=tools -jar servicio/target/ticketera-inventario-*.jar extract --layers --application-filename app.jar --destination /extraido \
    && chmod -R a+rX /extraido

# Imagen final sin shell ni gestor de paquetes, con un usuario sin privilegios (la misma base de la práctica 5)
FROM gcr.io/distroless/java21-debian13:nonroot@sha256:249e69f52732caa6fe4d316fbad209a624ca9652f9c3f61a0dfc91105bdee0e3
WORKDIR /app
# Capas ordenadas de la que menos cambia a la que más cambia
COPY --from=compilacion /extraido/dependencies/ ./
COPY --from=compilacion /extraido/spring-boot-loader/ ./
COPY --from=compilacion /extraido/snapshot-dependencies/ ./
COPY --from=compilacion /extraido/application/ ./
# Memoria máxima relativa al límite del contenedor y salida inmediata si se agota
ENV JAVA_TOOL_OPTIONS="-XX:MaxRAMPercentage=60 -XX:+ExitOnOutOfMemoryError"
# Puertos gRPC público e interno y puerto HTTP de métricas
EXPOSE 9090 9091 8081
# Descripción de la imagen
LABEL org.opencontainers.image.description="Servicio de inventario de la ticketera"
USER 65532:65532
# Arranque sin argumentos fijos, para que quien ejecute la imagen agregue migrar o sembrar
ENTRYPOINT ["/usr/bin/java", "-jar", "/app/app.jar"]
