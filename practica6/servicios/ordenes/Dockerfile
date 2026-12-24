# Imagen del servicio de Órdenes. Se construye desde practica6/, como las demás (scripts/construir-imagenes.sh):
#   docker build -f servicios/ordenes/Dockerfile -t ticketera/ordenes:p6 .

# Compilación con los protos de Inventario y los esquemas Avro compartidos, en las mismas rutas relativas del repositorio
FROM eclipse-temurin:21.0.13.1_2-jdk-noble AS compilacion
WORKDIR /fuente
COPY schemas/OrdenCreada-v1.avsc schemas/OrdenCreada-v2.avsc schemas/
COPY servicios/inventario/proto/ servicios/inventario/proto/
COPY servicios/ordenes/ servicios/ordenes/
WORKDIR /fuente/servicios/ordenes
RUN --mount=type=cache,target=/root/.m2 ./mvnw -B -q -DskipTests package \
    && java -Djarmode=tools -jar target/ticketera-ordenes-*.jar extract --layers --application-filename app.jar --destination /extraido \
    && chmod -R a+rX /extraido

# Imagen final sin shell ni gestor de paquetes, la misma base de Inventario
FROM gcr.io/distroless/java21-debian13:nonroot@sha256:249e69f52732caa6fe4d316fbad209a624ca9652f9c3f61a0dfc91105bdee0e3
WORKDIR /app
# Capas ordenadas de la que menos cambia a la que más cambia
COPY --from=compilacion /extraido/dependencies/ ./
COPY --from=compilacion /extraido/spring-boot-loader/ ./
COPY --from=compilacion /extraido/snapshot-dependencies/ ./
COPY --from=compilacion /extraido/application/ ./
# Memoria máxima relativa al límite del contenedor y salida inmediata si se agota
ENV JAVA_TOOL_OPTIONS="-XX:MaxRAMPercentage=60 -XX:+ExitOnOutOfMemoryError"
# Puerto gRPC y puerto HTTP de métricas
EXPOSE 50051 8081
# Descripción de la imagen
LABEL org.opencontainers.image.description="Servicio de órdenes de la ticketera"
# Usuario sin privilegios del contrato, el mismo que fija el Deployment
USER 10001:10001
ENTRYPOINT ["/usr/bin/java", "-jar", "/app/app.jar"]
