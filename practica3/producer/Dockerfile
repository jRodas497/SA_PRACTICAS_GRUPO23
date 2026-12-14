# Imagen del productor de órdenes. Se construye desde practica3/ porque el pom lee ../proto y ../schemas:
#   docker build -f producer/Dockerfile -t ticketera/productor-ordenes:dev .
# La misma imagen corre el servidor gRPC (por defecto) y la herramienta de duplicados:
#   java -cp /app/productor-ordenes.jar ticketera.ordenes.duplicados.HerramientaDuplicados --veces 100

# Etapa 1: compila con Maven y separa el jar en capas. Imágenes fijadas por digest: el build es repetible
FROM maven:3.9.16-eclipse-temurin-21-noble@sha256:99e61abcff91a9b1333463bd8451fb18495d6eba9250ac66a338b518f8278320 AS construccion
WORKDIR /fuente
COPY proto/ proto/
COPY schemas/ schemas/
COPY producer/pom.xml producer/
COPY producer/src/main/ producer/src/main/
# Las pruebas se corren con mvn test antes de construir; aquí no se compilan. La caché guarda ~/.m2 entre builds
RUN --mount=type=cache,target=/root/.m2 \
    mvn -B -ntp -f producer/pom.xml -Dmaven.test.skip=true package \
    && cp producer/target/productor-ordenes-*.jar productor-ordenes.jar \
    && java -Djarmode=tools -jar productor-ordenes.jar extract --layers --destination extraido

# Etapa 2: solo el JRE y el jar extraído. Las dependencias cambian poco y van en capas aparte del código
FROM eclipse-temurin:21.0.13_9-jre-noble@sha256:b4f9d2a0bc273417cf5219b7b832bbf0493ed500b7b57d5001d9f83374659060
RUN groupadd --system --gid 10001 productor \
    && useradd --system --uid 10001 --gid productor --no-create-home --shell /usr/sbin/nologin productor
WORKDIR /app
COPY --from=construccion /fuente/extraido/dependencies/ ./
COPY --from=construccion /fuente/extraido/spring-boot-loader/ ./
COPY --from=construccion /fuente/extraido/snapshot-dependencies/ ./
COPY --from=construccion /fuente/extraido/application/ ./
# Usuario numérico sin privilegios: Kubernetes puede comprobar runAsNonRoot
USER 10001:10001
EXPOSE 50051
# Configuración solo por entorno: KAFKA_BOOTSTRAP_SERVERS y SCHEMA_REGISTRY_URL son obligatorias
ENTRYPOINT ["java", "-XX:MaxRAMPercentage=75", "-jar", "/app/productor-ordenes.jar"]
