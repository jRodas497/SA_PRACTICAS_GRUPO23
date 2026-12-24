# Órdenes

Servicio gRPC que recibe `CrearOrden`, reserva el asiento en Inventario y, si la reserva sale bien, publica `OrdenCreada` en `ordenes.creadas` para que la cobre Pagos. Parte de `practica3/producer` (Java 21 y Spring Boot) y agrega la reserva, las métricas, las trazas, los logs JSON y las fallas controladas del [contrato](../../docs/contrato-integracion.md).

## Qué hace una compra

1. Valida la solicitud. Si algo está mal responde `INVALID_ARGUMENT` y no llama a nadie.
2. Llama a `ticketera.v1.InventarioService/ReservarAsiento` con `request_id = idempotency_key` y el comprador en la metadata `x-comprador-id` (si no viene, `comprador-demo`). El plazo de esa llamada es `INVENTARIO_PLAZO`, 5 s por defecto, para que una latencia inyectada en Inventario se vea como latencia y no como `DEADLINE_EXCEEDED`.
3. Si Inventario responde con error, Órdenes devuelve ese mismo estado con sus detalles (por ejemplo `FAILED_PRECONDITION` con `ASIENTO_NO_DISPONIBLE`) y no publica nada.
4. Si reservó, publica el evento con clave `ordenId`, el UUID v3 de `"orden:" + idempotencyKey`, igual que en la práctica 3.
5. Si Kafka no confirma, responde `UNAVAILABLE`. La reserva queda hecha, y un reintento con la misma clave recibe la misma reserva de Inventario y el mismo `ordenId`.

Órdenes no llama a `ConfirmarReserva`: la reserva vence sola a los 10 minutos.

El campo `asiento` mantiene su nombre de la práctica 3 y ahora acepta de 1 a 64 caracteres `A-Z`, `a-z`, `0-9` o `-`, así que sirve el `asiento_id` de Inventario (un UUID en minúsculas). La respuesta tiene un campo nuevo, `reserva_id` (número 8).

## Variables

| Variable | Por defecto | Para qué |
|---|---|---|
| `GRPC_PORT` | `50051` | Puerto gRPC, con la salud estándar `grpc.health.v1.Health` |
| `METRICAS_PORT` | `8081` | Puerto HTTP; solo atiende `/actuator/prometheus` |
| `KAFKA_BOOTSTRAP_SERVERS` | obligatoria | Broker de Kafka |
| `SCHEMA_REGISTRY_URL` | obligatoria | Registry con la API de Confluent |
| `TOPICO_ORDENES_CREADAS` | `ordenes.creadas` | Tópico de salida |
| `ORDEN_ESQUEMA_VERSION` | `1` | Versión de `OrdenCreada` (1 o 2) |
| `ESPERA_CONFIRMACION` | `10s` | Cuánto se espera el ack de Kafka |
| `INVENTARIO_ADDR` | `inventario:9090` | Dirección gRPC de Inventario |
| `INVENTARIO_PLAZO` | `5s` | Plazo de `ReservarAsiento` |
| `FALLA_LATENCIA`, `FALLA_TASA_ERRORES` | `0s`, `0` | Fallas controladas, como en el contrato |
| `OTEL_*` | ver contrato | SDK de OpenTelemetry, sin agente |

## Observabilidad

- **Métricas:** `ticketera_requests_total` y `ticketera_request_duration_seconds` con `service`, `method` y `code`, y los buckets del contrato. Solo se cuentan las llamadas que atiende Órdenes: la llamada a Inventario no aparece como `ReservarAsiento`. `ticketera_orders_created_total{service="ordenes"}` sube cuando la orden quedó reservada y publicada. Este contador se registra con el cliente de Prometheus directo, porque Micrometer le quita el sufijo `_created` y lo dejaría como `ticketera_orders_total`.
- **Trazas:** una sola traza por compra. El span `SERVER` de `CrearOrden` tiene como hijo el span manual `ordenes.crear_orden`, y debajo están el span `CLIENT` hacia Inventario y el `PRODUCER` `send ordenes.creadas`. El `traceparent` va en la metadata de gRPC y en los headers de Kafka. Sin `OTEL_EXPORTER_OTLP_ENDPOINT` los spans se siguen creando, aunque no se exportan, para no perder el `trace_id` de los logs ni la propagación.
- **Logs:** una línea JSON por evento con `level`, `service`, `message`, `trace_id` y `span_id`.
- **Fallas:** se aplican dentro del span manual, antes de reservar. El error es `INTERNAL` con razón `FALLA_CONTROLADA`, y cada falla deja un log `WARN` y un evento `falla.latencia` o `falla.error` en el span.

## Compilar y probar

Desde esta carpeta (el Maven del sistema de Ubuntu falla con el plugin de protobuf, por eso se usa el wrapper):

```bash
./mvnw -B test
```

Las pruebas no necesitan Docker ni clúster. Arman Inventario falso por gRPC, Kafka con `MockProducer` y el serializador Avro real, y un exportador de trazas en memoria.

La imagen se construye desde `practica6/`, igual que las demás:

```bash
docker build -f servicios/ordenes/Dockerfile -t ticketera/ordenes:p6 .
```

Corre con el usuario 10001 sobre la misma base distroless de Inventario, y expone los puertos 50051 y 8081.
