# Implementación Java — avance inicial

Este proyecto Spring Boot genera las clases gRPC desde el contrato compartido
`../../proto/evento.proto`. El contrato y las reglas están en estado propuesto,
pendientes de acuerdo del equipo. No se ha modificado el `.proto`.

## Archivos

- `pom.xml`: dependencias y generación de código desde la carpeta compartida.
  Java 21 y Spring Boot 4.2.0 se usan provisionalmente como en la práctica 1;
  las versiones definitivas deben acordarse y registrarse para el benchmark.
- `src/main/java/.../EventosApplication.java`: punto de entrada de Spring Boot.
- `src/main/resources/application.properties`: nombre y puerto gRPC configurable
  mediante `GRPC_PORT` (50051 por defecto).
- `src/test/java/.../ContratoCompartidoTest.java`: comprueba que se generan los
  nombres completos de ambos RPC esperados por el contrato compartido.
- `.gitignore`: evita subir el directorio `target/` generado por Maven.

## Compilar y probar

Desde esta carpeta, con Java 21 o superior y Maven:

```bash
mvn clean verify
```

Maven genera código en `target/`; no se versiona. Este bloque solo prepara el
proyecto y los stubs: **los RPC, la carga del dataset, el health de aplicación,
el contenedor y el benchmark todavía no están implementados ni comprobados**.
No utilizarlo para comparar rendimiento. La fecha y duración de una prueba piloto
no sustituyen las corridas oficiales del equipo.
