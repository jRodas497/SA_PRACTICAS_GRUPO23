# Servicio de Catálogo

## Estado de este bloque

El proyecto genera los stubs desde `../proto/catalogo.proto` y prepara PostgreSQL
mediante Flyway al arrancar. Los handlers de eventos y el interceptor JWT aún
están pendientes; este bloque no constituye una API funcional ni protegida.

## Conexión y arranque

Requiere Java 21 o superior, Maven y PostgreSQL. Definir en el entorno:

| Variable | Intención | Valor por defecto |
|---|---|---|
| `DB_HOST` | Host accesible desde el proceso Java | `localhost` |
| `DB_PORT` | Puerto PostgreSQL accesible desde Java | `5432` |
| `DB_NAME` | Base de datos ya creada | Obligatoria |
| `DB_USER` | Usuario de conexión | Obligatoria |
| `DB_PASSWORD` | Contraseña de conexión | Obligatoria |
| `CATALOG_GRPC_PORT` | Puerto del servidor gRPC | `50051` |

No guardar valores reales en este README ni en archivos versionados. Spring no
carga automáticamente el `.env` de Docker Compose: las variables deben estar
exportadas en la terminal que ejecuta Java.

Desde `catalogo/`:

```bash
mvn verify
java -jar target/catalogo-0.0.1-SNAPSHOT.jar
```

El PostgreSQL de `dev/` no publica un puerto al host. Esta ejecución local de
Java necesita una base accesible; en la integración con Compose se usará el
nombre del servicio PostgreSQL como `DB_HOST` dentro de su red.

## Esquema y migraciones

`src/main/resources/db/migration/V1__crear_eventos.sql` crea la tabla `eventos`:
UUID como clave primaria, nombre, descripción, fecha, ubicación y estado.
Las restricciones impiden nombres y ubicaciones vacíos y estados distintos de
`ACTIVO` o `CANCELADO`. La descripción puede estar vacía. El UUID se generará en
la aplicación. `TIMESTAMPTZ` representa un instante; PostgreSQL puede mostrarlo
en la zona horaria de la sesión sin cambiar el instante guardado.

Flyway registra las versiones aplicadas en `flyway_schema_history`. Un segundo
arranque no vuelve a crear la tabla ni borra sus datos. Una migración ya
compartida y aplicada no se edita: el siguiente cambio de esquema debe ir en
`V2__descripcion.sql`. No se habilita `baseline-on-migrate` para ocultar tablas
preexistentes sin historial.

## Intención de los archivos de este bloque

- `pom.xml`: incorpora JDBC y su pool de conexiones, integración de Flyway con
  Spring Boot, soporte Flyway para PostgreSQL y driver PostgreSQL. Las versiones
  se heredan del parent existente para mantenerlas coordinadas.
- `src/main/resources/application.properties`: construye la conexión con
  variables de entorno, limita la espera por una conexión del pool a 5 segundos
  y el pool a 5 conexiones. Ese límite no implementa los deadlines gRPC.
- `src/main/resources/db/migration/V1__crear_eventos.sql`: versiona la creación
  del esquema y aplica integridad también en la base de datos.
- `README.md`: permite a otro integrante ejecutar este avance y comprender sus
  límites sin depender de la conversación.

El código de `target/`, incluidos los stubs, se genera con Maven y no se sube a
Git. Para preparar Keycloak y PostgreSQL de desarrollo, consultar `dev/README.md`.

## Verificación realizada en este avance

Se ejecutó `mvn verify` y se arrancó el JAR dos veces contra un PostgreSQL 17
temporal aislado. Se comprobó que:

- el primer arranque aplica V1 y registra una migración exitosa;
- se puede insertar un evento con descripción vacía;
- PostgreSQL rechaza nombre vacío, ubicación vacía y estado desconocido;
- el segundo arranque conserva el evento y mantiene una sola aplicación de V1.

El contenedor temporal y su almacenamiento se eliminaron al terminar. Esta
verificación cubre el esquema y el arranque, no los RPC ni la seguridad pendiente.

## Repositorio JDBC

`domain/Evento.java` representa los datos del evento mediante un record inmutable;
`domain/EstadoEvento.java` enumera los dos estados persistidos. Ambos archivos
viven en `src/main/java/ticketera/catalogo/` y no dependen de Protobuf.

`persistence/EventoRepository.java` implementa crear, obtener, listar y cancelar
mediante `JdbcClient`. Los valores se pasan como parámetros SQL. Listar incluye
cancelados y ordena por fecha e ID; obtener y cancelar devuelven `Optional.empty()`
si el UUID no existe. Cancelar conserva el registro y sus demás datos. Las
escrituras son transaccionales. Los handlers futuros deberán validar las entradas,
generar el UUID y traducir los errores a estados gRPC; este repositorio todavía
no propaga deadlines.

`src/test/java/ticketera/catalogo/persistence/EventoRepositoryTest.java` comprueba
estas operaciones sobre PostgreSQL real, incluidos texto con apariencia de SQL,
orden, UTC, IDs inexistentes y cancelación repetida. Cada prueba revierte su
transacción. `pom.xml` incorpora las herramientas de prueba con alcance `test`.

`scripts/probar-persistencia.py` prepara una base desechable con un puerto local
libre, ejecuta Maven y elimina su contenedor y volumen al terminar. La contraseña
fija que contiene identifica exclusivamente esa base temporal, no una cuenta del
entorno de desarrollo. Requiere Python 3, Docker, Java y Maven:

```bash
python3 scripts/probar-persistencia.py
```

Sin `CATALOGO_DB_TEST=true`, Maven omite las cuatro pruebas de base de datos para
no conectarse accidentalmente a una base de desarrollo. El script activa esa
variable y define todas las variables DB apuntando a su base temporal.
