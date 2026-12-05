# El contexto de construcción es la raíz: Maven genera código desde ../proto.
FROM maven:3.9-eclipse-temurin-21 AS build
WORKDIR /app
COPY catalogo/pom.xml catalogo/pom.xml
COPY proto/ proto/
COPY catalogo/src/ catalogo/src/
RUN mvn -B -ntp -f catalogo/pom.xml -DskipTests package

FROM eclipse-temurin:21-jre
WORKDIR /app
RUN groupadd --system catalogo && useradd --system --gid catalogo catalogo
COPY --from=build --chown=catalogo:catalogo /app/catalogo/target/catalogo-0.0.1-SNAPSHOT.jar app.jar
USER catalogo
EXPOSE 18081
ENTRYPOINT ["java", "-jar", "/app/app.jar"]
