# Servicio de Catálogo

## Estado de este bloque

HTTP REST/JSON es el transporte principal provisional según
[ADR-001](../docs/adr/ADR-001-transporte-comunicacion.md). Las cuatro rutas
reutilizan `CatalogoService` y PostgreSQL. HTTP incorpora validación JWT, roles y límites de espera; las pruebas registradas
incluyen Keycloak real, rotación de llaves y plazos de PostgreSQL. Los adaptadores HTTP y gRPC están
desactivados por defecto; la seguridad implementada para el proyecto es HTTP.
Se conserva el contrato Protobuf y su adaptador. Los apartados gRPC documentan
ese avance conservado, no el transporte principal vigente.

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
verificación cubrió el esquema y el arranque; las pruebas posteriores de RPC y
seguridad se describen en sus respectivas secciones.

## Repositorio JDBC

`domain/Evento.java` representa los datos del evento mediante un record inmutable;
`domain/EstadoEvento.java` enumera los dos estados persistidos. Ambos archivos
viven en `src/main/java/ticketera/catalogo/` y no dependen de Protobuf.

`persistence/EventoRepository.java` implementa crear, obtener, listar y cancelar
mediante `JdbcClient`. Los valores se pasan como parámetros SQL. Listar incluye
cancelados y ordena por fecha e ID; obtener y cancelar devuelven `Optional.empty()`
si el UUID no existe. Cancelar conserva el registro y sus demás datos. Las
escrituras son transaccionales. La capa de aplicación valida las entradas y los
controladores traducen las respuestas al transporte. El repositorio aplica el plazo
HTTP restante a las sentencias PostgreSQL; gRPC no propaga su deadline aquí.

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

## Handlers gRPC

`src/main/java/ticketera/catalogo/grpc/CatalogoGrpcService.java` adapta los cuatro
RPC a `CatalogoService`, convierte entre dominio y Protobuf y traduce errores
a códigos gRPC. Comprueba el formato de Timestamp antes de convertirlo. El
servicio de aplicación valida los datos de negocio y genera el UUID. No
impone que la fecha sea futura. PostgreSQL conserva precisión de microsegundos,
por lo que una fecha recibida con nanosegundos se devuelve con la precisión
persistida. Los errores al cliente no incluyen SQL ni causas internas.

| Caso | Código gRPC |
|---|---|
| Datos inválidos | `INVALID_ARGUMENT` |
| UUID válido inexistente | `NOT_FOUND` |
| Fallo de conexión o acceso transitorio | `UNAVAILABLE` |
| Otro error de almacenamiento o error inesperado | `INTERNAL` |

`application.properties` incorpora `CATALOGO_GRPC_ENABLED`, desactivado por
defecto. Para probar manualmente este avance exclusivamente en local, exportar
`CATALOGO_GRPC_ENABLED=true` antes de arrancar Java. gRPC no tiene una política de roles equivalente a HTTP y no debe habilitarse para integración.

`src/test/java/ticketera/catalogo/grpc/CatalogoGrpcServiceTest.java` realiza llamadas
por un canal gRPC real a un puerto asignado dinámicamente y comprueba el ciclo
completo y los errores de validación contra PostgreSQL. Requiere una base de
pruebas exclusiva: limpia `eventos` antes y después de cada prueba.

`src/test/java/ticketera/catalogo/grpc/CatalogoGrpcErrorTest.java` simula fallos de
almacenamiento e inesperados para verificar los códigos y que no se filtren sus
detalles. Estas pruebas no necesitan PostgreSQL.

El mismo comando `python3 scripts/probar-persistencia.py` ejecuta ahora tanto
las pruebas del repositorio como las de los handlers. Las pruebas gRPC con BD
solo se activan con `CATALOGO_DB_TEST=true`; las de errores se ejecutan siempre.

## Separación conforme a la guía actualizada

- `src/main/java/ticketera/catalogo/application/CatalogoService.java`: concentra
  las cuatro operaciones, UUID, campos obligatorios y rango de fechas; no importa
  clases gRPC, HTTP ni Protobuf. Puede reutilizarse desde otro transporte.
- `application/EventoNoEncontradoException.java`, bajo la misma raíz Java:
  representa ausencia sin imponer un código de transporte.
- `src/test/java/ticketera/catalogo/application/CatalogoServiceTest.java`: comprueba
  que datos inválidos no ejecuten persistencia y que el negocio funcione sin
  mensajes Protobuf.
- `src/test/java/ticketera/catalogo/grpc/CatalogoGrpcErrorTest.java`: ahora simula
  la capa de aplicación para seguir comprobando la traducción de errores.
- `../docs/catalogo-api.md`: registra el transporte pendiente de confirmación,
  contrato HTTP candidato y acuerdos necesarios para integración. No afirma
  que existan rutas REST.

La persistencia y el contrato Protobuf se conservan. ADR-001 adopta HTTP/JSON
provisionalmente, reutilizando la capa de aplicación existente.

## Transporte HTTP principal: archivos e intención

- `src/main/java/ticketera/catalogo/http/EventoController.java`: define las cuatro
  rutas y sus cuerpos JSON, delega negocio y devuelve 201/Location al crear.
- `src/main/java/ticketera/catalogo/http/ApiExceptionHandler.java`: traduce errores
  a 400, 404, 503 o 500 con un cuerpo consistente, sin detalles internos.
- `src/test/java/ticketera/catalogo/http/EventoHttpTest.java`: usa HTTP real con
  un puerto aleatorio y PostgreSQL temporal para probar el ciclo y errores.
- `pom.xml`: añade el starter MVC de Spring Boot, que incluye servidor HTTP y JSON.
- `application.properties`: configura puerto 18081, escucha local y activación
  explícita `CATALOGO_HTTP_ENABLED=true`; oculta detalles del error del servidor.
- `../docs/adr/ADR-001-transporte-comunicacion.md`: conserva la decisión del equipo,
  alternativas, motivos, consecuencias y condición de revisión.
- `../docs/catalogo-api.md`: especifica rutas, JSON, códigos y acuerdos pendientes.

Las pruebas HTTP con BD también se ejecutan con
`python3 scripts/probar-persistencia.py`. Sus pruebas limpian `eventos` y requieren
una base exclusiva. Para una ejecución manual de desarrollo, exportar las
variables DB y `CATALOGO_HTTP_ENABLED=true` antes de arrancar el JAR; consultar el
contrato HTTP para ejemplos. HTTP requiere Bearer y verifica los permisos configurados.

## Seguridad HTTP

`src/main/java/ticketera/catalogo/security/SeguridadHttp.java` configura Spring
Security Resource Server, verifica tokens RS256 mediante JWKS y valida emisor,
audiencia y expiración. Lee roles de `realm_access.roles` y aplica la matriz de
permisos por método y ruta. Las rutas desconocidas se deniegan. Los errores de
autenticación y autorización son 401 y 403 respectivamente.

`application.properties` define `KEYCLOAK_ISSUER`, `KEYCLOAK_JWKS_URL` y
`CATALOGO_AUDIENCE`; por defecto apuntan al realm de desarrollo `ticketera` y
audiencia `catalogo`. El issuer debe coincidir exactamente con el claim `iss`;
la URL JWKS puede ser una dirección de red interna que apunte al mismo realm.
Para publicar HTTP en Compose se debe configurar la dirección de escucha y
coordinar las tres variables con el integrante 1.

`EventoHttpTest.java` usa un decodificador simulado para probar las respuestas
HTTP y los doce cruces de método/rol: no prueba firmas reales. Las pruebas con
Keycloak real están en la sección siguiente.

`CatalogoGrpcServiceTest.java` desactiva la seguridad automática gRPC solo en
ese test para seguir probando el adaptador conservado; no demuestra seguridad
gRPC.

## Pruebas con Keycloak real

`scripts/probar-jwt-keycloak.sh` usa tokens reales emitidos por el realm de
`dev/` (solo `bash` y `curl`). Con el entorno levantado y el Catálogo en HTTP:

```bash
# Catálogo dentro de la red del entorno: JWKS por red interna, issuer público.
docker run -d --name catalogo-dev-app --network catalogo-dev_default \
  --env-file catalogo/dev/.env -e DB_HOST=postgres \
  -e CATALOGO_HTTP_ENABLED=true -e CATALOGO_HTTP_ADDRESS=0.0.0.0 \
  -e KEYCLOAK_ISSUER=http://localhost:18080/realms/ticketera \
  -e KEYCLOAK_JWKS_URL=http://keycloak:8080/realms/ticketera/protocol/openid-connect/certs \
  -p 127.0.0.1:18081:18081 -v "$PWD/catalogo/target:/app" \
  eclipse-temurin:21-jre java -jar /app/catalogo-0.0.1-SNAPSHOT.jar

set -a; . catalogo/dev/.env; set +a
bash catalogo/scripts/probar-jwt-keycloak.sh                         # ~5 s
ESPERAR_VENCIMIENTO=1 bash catalogo/scripts/probar-jwt-keycloak.sh   # + token vencido, ~6 min
```

Compilar con `mvn clean package`: `package` sin `clean` puede dejar migraciones
antiguas en `target/classes` y Flyway rechaza dos migraciones con la misma versión.

Resultado del 04/12/2026:

| Caso | Esperado | Obtenido |
|---|---|---|
| Matriz: 4 rutas × `comprador1`, `organizador1`, `admin1`, `sinrol1` | 200/201 o 403 según la matriz | 16/16 correctos |
| Sin token / token malformado | 401 | 401 |
| Firma alterada | 401 | 401 |
| Audiencia incorrecta (token de `admin-cli`, mismo realm) | 401 | 401 |
| Issuer incorrecto (token del realm `master`) | 401 | 401 |
| Token vencido (consultado 6 min 10 s después de emitido) | 401 | 401 |

Se verificó que los tokens de los casos negativos existen y traen solo el defecto
probado (el de `master` difiere además en audiencia).

### Rotación de llave (manual, con `kcadm.sh`)

1. Se creó en `ticketera` un proveedor `rsa-generated` con prioridad 200.
   Keycloak firma desde entonces con el nuevo `kid`.
2. Token nuevo → 200 **sin reiniciar el Catálogo** (misma hora de inicio del
   contenedor): ante un `kid` desconocido se descarga de nuevo el JWKS.
3. El token anterior siguió en 200: Keycloak mantiene publicada la llave previa.
4. Una llave con `active=false` (pasiva) **sigue publicada** en el JWKS; solo
   deja de firmar. Para retirarla hay que usar `enabled=false` o eliminarla.
5. Tras deshabilitarla, el JWKS ya no la publica, pero el Catálogo siguió
   aceptando sus tokens unos 4 min 40 s (consultas cada 15 s) por la caché del
   JWKS. El 401 posterior indicó `no matching key(s) found` en la cabecera
   `WWW-Authenticate`, no vencimiento: el token aún estaba dentro de la
   tolerancia de reloj de 60 s que Spring aplica por defecto a `exp`.

Conclusión: rotar la llave no revoca de inmediato los tokens ya emitidos. El
límite real es la vida del token (5 min) y la caché del JWKS.

## Plazos (deadlines) HTTP

HTTP no transporta deadlines como gRPC. Cada petición recibe un plazo:
`min(X-Timeout-Ms, CATALOGO_TIMEOUT_MAX_MS)` (máximo por defecto 3000 ms). El
cliente puede acortarlo, nunca ampliarlo; una cabecera ausente o inválida usa
el máximo. `PlazoHttpFilter` lo fija antes de Spring Security.

Antes de cada sentencia, `EventoRepository` traslada el tiempo restante a
PostgreSQL con `set_config('statement_timeout', ms, true)` (solo para esa
transacción). Al agotarse, **PostgreSQL cancela la sentencia** (SQLSTATE 57014);
Spring la traduce a `QueryTimeoutException`. Si el plazo ya se agotó antes de
empezar, no se ejecuta SQL (`PlazoAgotadoException`). Ambos casos responden
**504** con `{"codigo":"DEADLINE_EXCEEDED", ...}`.

`scripts/probar-plazo.sh` usa una demora real: otra sesión bloquea `eventos`.

```bash
set -a; . catalogo/dev/.env; set +a
bash catalogo/scripts/probar-plazo.sh
```

Resultado del 04/12/2026:

| Caso | Resultado |
|---|---|
| Tabla bloqueada, `X-Timeout-Ms: 1000` | 504 en ~1.0 s |
| Sentencias del Catálogo esperando en PostgreSQL tras el 504 | 0 |
| Tabla bloqueada, sin cabecera | 504 en ~3.0 s |
| Tabla bloqueada, `X-Timeout-Ms: 60000` | 504 en ~3.0 s (no amplía) |
| `POST` con `X-Timeout-Ms: 1` | 504 y ningún evento creado |

### Espera al consultar JWKS

`JWKS_TIMEOUT_MS` limita por separado la espera de conexión y de lectura de la
respuesta JWKS; por defecto es 500 ms y debe ser mayor que cero. Si la petición
HTTP dispone de menos tiempo, cada límite se reduce al plazo restante al iniciar
la consulta. Se conserva la caché de Spring Security, sin consultar Keycloak por
cada llamada con una llave conocida. Si no se puede verificar un token, la
solicitud no obtiene acceso.

Los límites son por operación de red: no constituyen un límite total estricto de
la petición. Conexión y lectura pueden acumularse, y la resolución DNS, tiempos
entre lecturas, concurrencia o validación no están limitados por un cronómetro
general. Un fallo de JWKS se trata como fallo de autenticación/proveedor, no
necesariamente como un 504 de plazo. El mecanismo de PostgreSQL sigue aplicando
el tiempo restante al llegar al repositorio.

`src/test/java/ticketera/catalogo/security/JwksTimeoutTest.java` crea un servidor
JWKS local: comprueba una firma de prueba real, la reutilización de la caché y el
límite de espera frente a una respuesta lenta. Las llaves y tokens se generan
únicamente en la prueba; la aplicación no emite tokens propios.

La configuración del cliente HTTP para JWKS está en `SeguridadHttp.java`; cada
consulta usa su propia configuración para evitar compartir límites mutables entre
peticiones concurrentes. La configuración usa la interfaz `RestOperations` que
Spring Security proporciona para personalizar las esperas del JWKS.

## Construcción del contenedor

El Dockerfile se construye desde la raíz del repositorio porque Maven genera
código desde `proto/catalogo.proto`:

```bash
docker build -f catalogo/Dockerfile -t ticketera-catalogo .
```

`Dockerfile` usa Maven y Java 21 para compilar; copia solo el JAR a una segunda
imagen con Java 21 y ejecuta la aplicación como usuario sin privilegios. La
compilación de la imagen omite la ejecución de pruebas: para ejecutarlas usar
`python3 catalogo/scripts/probar-persistencia.py` desde la raíz. El `.dockerignore`
de la raíz excluye archivos de entorno, dependencias locales y resultados de
compilación del contexto de Docker.

El Compose grupal ya configura el contexto y las variables de conexión de
Catálogo. El realm grupal y Compose usan audiencia `ticketera-catalogo`; el
entorno `catalogo/dev` usa `catalogo`. El issuer público y la URL interna del
JWKS deben apuntar al mismo realm. Coordinar el Compose y los valores definitivos
con el integrante 1.

Verificación del 04/12/2026: se construyó la imagen y se levantaron PostgreSQL,
Keycloak y Catálogo con el Compose grupal en un proyecto temporal aislado. Se
aplicó la migración y `GET /eventos` devolvió la lista vacía con un token real de
la cuenta `ticketera-reportes` por Client Credentials; sin token devolvió 401.
Se eliminaron el proyecto y el volumen temporales. En esa primera prueba no se arrancó Reportes; la prueba posterior se describe
en la sección siguiente.

### Prueba de integración con Reportes

El 04/12/2026 se probaron Catálogo en `b7045b7` y Reportes en `c72f16f`
en una copia temporal, con PostgreSQL y Keycloak del Compose grupal. En un
proyecto Docker aislado se insertó un evento activo directamente en la base de
pruebas y se llamó dos veces a `GET /reportes/eventos-por-fecha`: el resumen
incluyó un evento activo y `X-Solicitudes-Token` permaneció en 1. Esto comprueba
que Reportes consultó Catálogo y reutilizó el token en esas dos llamadas; no
verifica la creación HTTP del evento ni la renovación tras su vencimiento. Los
contenedores y el volumen temporales se eliminaron al finalizar.
