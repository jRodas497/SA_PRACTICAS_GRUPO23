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

Los nombres de Services y URLs definitivos los fija `docs/config-p3.md` (integrante 1).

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
mvn test                         # 87 pruebas; RegistryRealTest se omite sin Registry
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

## Pendiente de la plataforma

- Publicación real en `ordenes.creadas` con Kafka de Strimzi: partición por clave, offset y `ProducerId`.
- `RegistryRealTest` contra el Apicurio del clúster.
