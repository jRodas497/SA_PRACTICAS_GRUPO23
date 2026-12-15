# Productor de Órdenes

Servicio Spring Boot que recibe `CrearOrden` por gRPC, valida la solicitud, arma el evento
`OrdenCreada` y lo publica en Avro en el tópico `ordenes.creadas`. Responde solo cuando Kafka
confirma la escritura con `acks=all`. No cobra: eso lo hace el consumidor de Pagos.

Contrato: [docs/contratos.md](../docs/contratos.md) y [schemas/README.md](../schemas/README.md).

## Piezas

| Paquete | Qué hace |
|---|---|
| `dominio` | `SolicitudOrden`, reglas de validación y `OrdenCreada` con `ordenId` determinista |
| `aplicacion` | Caso de uso `CrearOrden` y el puerto `PublicadorOrdenes`; no conoce Kafka ni gRPC |
| `grpc` | `OrdenesGrpcService`: traduce proto ↔ caso de uso y cada error a su código gRPC |
| `kafka` | `PublicadorKafka` (adaptador del puerto), mapeo a Avro y configuración del productor |
| `duplicados` | Herramienta que publica N veces el mismo `OrdenCreada`, sin el servidor gRPC |

## Configuración

Todo se configura por variables de entorno. Sin las dos obligatorias el productor no arranca.

| Variable | Por defecto | Uso |
|---|---|---|
| `KAFKA_BOOTSTRAP_SERVERS` | obligatoria | Bootstrap de Kafka (Service de Strimzi) |
| `SCHEMA_REGISTRY_URL` | obligatoria | API compatible con Confluent de Apicurio: `http://<host>:<puerto>/apis/ccompat/v7` |
| `ORDEN_ESQUEMA_VERSION` | `1` | Versión de `OrdenCreada` con la que escribe: `1` o `2` |
| `TOPICO_ORDENES_CREADAS` | `ordenes.creadas` | Tópico de destino |
| `ESPERA_CONFIRMACION` | `10s` | Cuánto espera la confirmación de Kafka antes de responder `UNAVAILABLE` |
| `GRPC_PORT` | `50051` | Puerto del servidor gRPC |

Los nombres de Services y URLs están en `docs/config-p3.md` (integrante 1): dentro del clúster,
`KAFKA_BOOTSTRAP_SERVERS=ticketera-kafka-bootstrap:9092` y
`SCHEMA_REGISTRY_URL=http://apicurio-registry:8080/apis/ccompat/v7`.

## Productor Kafka

| Propiedad | Valor | Por qué |
|---|---|---|
| `enable.idempotence` | `true` | Un reintento de red no duplica el lote: el broker descarta la secuencia repetida |
| `acks` | `all` | El líder confirma cuando todas las réplicas sincronizadas tienen el registro |
| `retries` / `max.in.flight.requests.per.connection` | máximo / `5` | Condiciones de la idempotencia; con 5 o menos no se desordena |
| `delivery.timeout.ms` | `ESPERA_CONFIRMACION` | Kafka deja de reintentar cuando `CrearOrden` deja de esperar |
| `request.timeout.ms` / `max.block.ms` | `5000` (o la mitad de la espera) | Acota cada solicitud y la espera de metadatos en `send()` |
| `auto.register.schemas` | `false` | El productor solo busca el id; registrar es tarea del script de la plataforma |

Las propiedades se declaran explícitas aunque Kafka 3+ las traiga por defecto: si alguien cambia
`acks` a `1`, el productor no arranca, en vez de apagar la idempotencia sin avisar.

**La idempotencia del productor no es la del negocio.** Evita duplicados por reintentos de red dentro
de una misma sesión del productor. Dos llamadas a `CrearOrden` con la misma clave son dos registros
en el tópico (mismo `ordenId`, misma partición); que haya un solo cobro lo garantiza el consumidor
con Redis y su registro de cobros.

## Errores

| Situación | Excepción observada | Código gRPC |
|---|---|---|
| Campo inválido | `SolicitudInvalidaException` | `INVALID_ARGUMENT`, con cada campo |
| Sin metadatos del tópico (broker caído) | `TimeoutException: Topic … not present in metadata after 5000 ms` | `UNAVAILABLE` |
| El broker rechaza (p. ej. `NotEnoughReplicas`) o no confirma a tiempo | `ExecutionException` / tiempo agotado | `UNAVAILABLE` |
| Registry caído | `SerializationException` por `ConnectException` | `UNAVAILABLE` |
| Esquema no registrado | `RestClientException` 404 (40401 o 40403) | `FAILED_PRECONDITION` |
| Otro error | cualquiera | `INTERNAL`, sin detalles al cliente |

Los logs llevan `ordenId`, tópico, partición, offset y versión; no llevan montos ni datos del cliente.

## Pruebas

```bash
cd producer
mvn test                         # 114 pruebas; RegistryRealTest se omite sin Registry
```

Contra un Registry real con `OrdenCreada` v1 y v2 registrados en `ordenes.creadas-value`:

```bash
mvn test -Dtest=RegistryRealTest -Dticketera.registry.url=http://127.0.0.1:18095/apis/ccompat/v7
```

## Ejecución local

```bash
mvn -q package -DskipTests
GRPC_PORT=15051 KAFKA_BOOTSTRAP_SERVERS=<bootstrap> \
SCHEMA_REGISTRY_URL=http://<registry>/apis/ccompat/v7 \
java -jar target/productor-ordenes-0.1.0-SNAPSHOT.jar

grpcurl -plaintext 127.0.0.1:15051 list
grpcurl -plaintext -d '{"evento_id":"EVT-ESTADIO-0001","asiento":"NORTE-F05-12","monto":35000,
  "moneda":"GTQ","idempotency_key":"idem-demo-0001"}' 127.0.0.1:15051 ticketera.v1.OrdenesService/CrearOrden
```

El log de arranque muestra la configuración efectiva (`acks = -1`, `enable.idempotence = true`) y la
línea `Instantiated an idempotent producer.`. La línea `ProducerId set to … with epoch …` aparece con
el primer envío a un broker real.

## Imagen

Se construye desde `practica3/`, porque el `pom.xml` lee `../proto` y `../schemas`:

```bash
docker build -f producer/Dockerfile -t ticketera/productor-ordenes:dev .
kind load docker-image ticketera/productor-ordenes:dev --name <clúster>
```

- Dos etapas: Maven 3.9.16 con Temurin 21 compila, y la imagen final lleva solo el JRE 21.0.13. Las
  dos imágenes base están fijadas por digest.
- El jar va extraído en capas: las dependencias (55 MB) en una y el código (90 kB) en otra. Un cambio
  de código solo reconstruye la capa pequeña.
- Corre como el usuario 10001 (no root) y expone el puerto 50051. No lleva configuración ni secretos:
  todo entra por variables de entorno.
- El build no corre las pruebas: se corren antes con `mvn test`. `Dockerfile.dockerignore` deja entrar
  solo `pom.xml`, `src/main/`, `proto/` y los `.avsc`.

## Herramienta de duplicados

Publica el mismo `OrdenCreada` N veces (100 por defecto) directo en Kafka, sin el servidor gRPC. Sirve
para la prueba de duplicados del consumidor. Va en la misma imagen y usa las mismas variables, la misma
configuración idempotente y el mismo adaptador que el servidor:

```
publish-duplicates [--veces N] [--idempotency-key CLAVE] [--version 1|2]
```

- Llama N veces al caso de uso `CrearOrden` con la misma solicitud y el reloj congelado. Así `ordenId`,
  `fecha` y los demás campos son idénticos en todos los envíos, y la clave Kafka es siempre el `ordenId`.
- Cada envío espera la confirmación de Kafka (`acks=all`). Si un envío falla, se detiene ahí y no lo
  cuenta como confirmado.
- Si no se pasa `--idempotency-key`, genera una (`dup-<uuid>`). Con la misma clave sale el mismo `ordenId`.
- La versión sale de `--version` o, si no se pasa, de `ORDEN_ESQUEMA_VERSION`. En v2 agrega
  `metodoPago = "TARJETA"`.
- La orden de prueba es `EVT-PRUEBA-DUPLICADOS`, asiento `DUP-F01-01`, 35000 GTQ.

stdout lleva solo una línea JSON; el log va a stderr:

```json
{"ordenId":"…","idempotencyKey":"…","enviados":100,"confirmados":100,"particion":1,"offsetInicial":40,"offsetFinal":139}
```

Si falla, `particion` y los offsets quedan en `null` cuando no hubo confirmaciones, y se agrega
`"error":"MOTIVO: detalle"`.

| Código de salida | Significado |
|---|---|
| `0` | Kafka confirmó los N envíos |
| `1` | Falló la publicación (sin confirmación, esquema no registrado, broker caído) |
| `2` | Opciones o variables inválidas; no se publicó nada |

En el tópico quedan N registros con la misma clave en la misma partición. La idempotencia del productor
no los junta, porque cada envío es una llamada distinta y no un reintento de red. Que haya un solo cobro
lo garantiza el consumidor.

En el clúster se corre como Job con [scripts/publish-duplicates.sh](../scripts/publish-duplicates.sh).
El script acepta las mismas opciones e imprime la misma línea JSON. Solo acepta contextos `kind-*`.
El Job tiene `backoffLimit: 0`, porque un reintento mandaría otros N mensajes.

Fuera del Job, por ejemplo para revisar la imagen, si el bootstrap de Strimzi y el Registry son
alcanzables desde el contenedor:

```bash
docker run --rm --entrypoint java -e KAFKA_BOOTSTRAP_SERVERS=<bootstrap> \
  -e SCHEMA_REGISTRY_URL=http://<registry>/apis/ccompat/v7 ticketera/productor-ordenes:dev \
  -cp /app/productor-ordenes.jar ticketera.ordenes.duplicados.HerramientaDuplicados --veces 100
```

## Comprobado en el clúster

- Publicación real en `ordenes.creadas` con Kafka de Strimzi: las 100 copias de cada orden quedaron en la
  misma partición, elegida por la clave, con 100 confirmados y offsets consecutivos (por ejemplo,
  `ordenes.creadas-1`, offsets 100 a 199). Evidencia en `publicacion.json` de cada ronda de
  [`evidence/duplicates/20261215-093838/`](../evidence/duplicates/20261215-093838/).
- Serializador contra el Apicurio del clúster: `scripts/schema-evolution.sh` comprobó que la cabecera de
  cada mensaje lleva el id que asignó el Registry (1 para v1 y 4 para v2), en
  [`evidence/schema-evolution/20261215-094518/`](../evidence/schema-evolution/20261215-094518/).
  `RegistryRealTest` sigue siendo una prueba local opcional: solo corre si se pasa
  `-Dticketera.registry.url`.
