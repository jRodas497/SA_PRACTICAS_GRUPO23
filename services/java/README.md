# Implementación Java — avance inicial

Este proyecto Spring Boot genera las clases gRPC desde el contrato compartido
`../../proto/evento.proto`. El contrato y las reglas están en estado propuesto,
pendientes de acuerdo del equipo. No se ha modificado el `.proto`.

## Archivos

- `pom.xml`: dependencias para gRPC y lectura JSON, y generación de código desde
  la carpeta compartida.
  Java 21 y Spring Boot 4.2.0 se usan provisionalmente como en la práctica 1;
  las versiones definitivas deben acordarse y registrarse para el benchmark.
- `src/main/java/.../EventosApplication.java`: punto de entrada de Spring Boot.
- `src/main/resources/application.properties`: nombre y puerto gRPC configurable
  mediante `GRPC_PORT` (50051 por defecto).
- `src/test/java/.../ContratoCompartidoTest.java`: comprueba que se generan los
  nombres completos de ambos RPC esperados por el contrato compartido.
- `data/EventoDato.java`: representa un evento del archivo compartido.
- `data/EventosMemoria.java`: carga el JSON al arrancar, comprueba campos, fecha e
  IDs, conserva el orden y crea un índice para buscar por ID sin consultar disco.
- `src/test/java/.../data/EventosMemoriaTest.java`: verifica el archivo común y
  que se rechacen datos inválidos. Sus archivos de prueba son temporales.
- `.gitignore`: evita subir el directorio `target/` generado por Maven.

## Compilar y probar

Desde esta carpeta, con Java 21 o superior y Maven:

```bash
mvn clean verify
```

Maven genera código en `target/`; no se versiona. El servicio usa `EVENTOS_PATH` para localizar el JSON; su valor predeterminado es
`/data/eventos.json` para el futuro contenedor. Para arrancar el JAR localmente
con el archivo compartido, desde `services/java/`:

```bash
EVENTOS_PATH=../../data/eventos.json java -jar target/eventos-java-0.1.0-SNAPSHOT.jar
```

El arranque falla si el archivo falta o no cumple las reglas propuestas: arreglo
de al menos 50 eventos, campos de texto presentes, IDs no vacíos y únicos, fecha
UTC `yyyy-MM-ddTHH:mm:ssZ` válida. El dataset oficial tiene 1,000 eventos. La
lista mantiene el orden del archivo, la búsqueda distingue mayúsculas y no
recorta el ID. Estas reglas siguen pendientes de acuerdo del equipo.

**Los handlers RPC, el health de aplicación, el contenedor y el benchmark todavía
no están implementados ni comprobados.**
No utilizarlo para comparar rendimiento. La fecha y duración de una prueba piloto
no sustituyen las corridas oficiales del equipo.
