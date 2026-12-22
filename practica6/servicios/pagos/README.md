# Pagos (Go)

Consume `OrdenCreada` de `ordenes.creadas` en el consumer group `pagos`, cobra cada orden una sola vez con una pasarela simulada y publica `PagoProcesado` en `pagos.procesados`. Lo que no se puede procesar va a `ordenes.dlq`. No mueve dinero.

Viene de `practica3/consumer`. La lógica de idempotencia, reintentos y DLQ no cambió: está explicada en [`consumidor-idempotente.md`](../../../practica3/docs/consumidor-idempotente.md). Esta práctica agrega trazas, métricas, logs con contexto y fallas controladas.

## Qué se agregó

| Paquete | Qué hace |
|---|---|
| `internal/observabilidad` | Logger JSON con `trace_id` y `span_id`, SDK de OpenTelemetry y métricas de Prometheus |
| `internal/consumidor/trazas.go` | Lee y escribe el `traceparent` en los headers de Kafka; spans `CONSUMER` y `PRODUCER` |
| `internal/procesador/observador.go` | Código de resultado de cada intento y cierre del span de negocio |
| `internal/pasarela/fallas.go` | Latencia y errores controlados |
| `cmd/emisor` | Publica compras sintéticas para probar sin Órdenes ni Inventario |

## Spans

| Span | Tipo | Padre |
|---|---|---|
| `process ordenes.creadas` | CONSUMER | El `traceparent` del mensaje. Hay uno por intento |
| `cobrar orden` | INTERNAL, manual | `process ordenes.creadas`. Contiene los reintentos y la latencia de la pasarela |
| `send pagos.procesados`, `send ordenes.dlq` | PRODUCER | `process ordenes.creadas` |

Pagos no atiende gRPC, así que no tiene spans automáticos de gRPC.

## Métricas (`GET /metrics`, puerto 8081)

| Métrica | Tipo | Etiquetas | Para qué sirve |
|---|---|---|---|
| `ticketera_requests_total` | counter | `service`, `method`, `code` | Tasa y errores |
| `ticketera_request_duration_seconds` | histogram | `service`, `method`, `code` | p50, p95 y p99 |
| `ticketera_payments_approved_total` | counter | `service` | Pagos aprobados |
| `ticketera_payments_rejected_total` | counter | `service` | Pagos rechazados |
| `ticketera_trace_exports_total` | counter | `service`, `result` | Detectar que Pagos no llega al Collector |

Una petición es **un intento de procesar un mensaje**. `method` siempre vale `ProcesarOrden` y `code` toma uno de estos valores:

| `code` | Qué pasó | Qué ocurre con el mensaje |
|---|---|---|
| `OK` | Se cobró (aprobado o rechazado) o era un duplicado | Se confirma |
| `INVALID_ARGUMENT` | Mensaje ilegible o con datos inválidos | DLQ |
| `ALREADY_EXISTS` | La clave de idempotencia pertenece a otra orden | DLQ |
| `UNAVAILABLE` | La pasarela falló los tres intentos | DLQ |
| `ABORTED` | Otro proceso tiene la orden | Se reintenta |
| `INTERNAL` | Falló Kafka, Redis, el Registry o el registro de cobros | Se reintenta |

Un pago rechazado es un resultado de negocio, no un error: no sube la tasa de errores.

## Configuración

Las variables comunes están en el [contrato](../../docs/contrato-integracion.md). Propias de Pagos:

| Variable | Por defecto | Uso |
|---|---|---|
| `FALLA_LATENCIA` | `0s` (máximo `4s`) | Espera antes de cada cobro |
| `FALLA_TASA_ERRORES` | `0` | Fracción de órdenes, de 0 a 1, cuyo cobro falla siempre |
| `COBRO_MONTO_MAXIMO` | `10000000` | Por encima, en centavos, la pasarela rechaza |
| `COBRO_PREFIJO_FALLA` | `falla-cobro-` | Claves cuyo cobro falla siempre; si sigue un dígito n (`falla-cobro-2-...`), solo las primeras n veces. `ninguno` lo desactiva |
| `COBRO_PAUSA_REINTENTO` | `1s` (`200ms` en el manifiesto) | Tras la falla n espera n veces este valor |
| `LEASE_PROCESAMIENTO` | `30s` | Duración del lease en Redis |
| `HEALTH_PORT` | `8081` | Salud, métricas y consultas |

El máximo de `FALLA_LATENCIA` queda por debajo del lease mínimo: con una espera mayor, el lease podría vencer durante el cobro. La tasa de errores se decide con un hash del `ordenId`, así que los reintentos de una orden dan siempre el mismo resultado.

## Construir y probar

Desde `practica6/`. Las pruebas no necesitan Kafka ni Redis:

```bash
(cd servicios/pagos && go vet ./... && go test ./...)
scripts/construir-imagenes.sh pagos
```

Sin Go instalado, las mismas pruebas en un contenedor:

```bash
docker run --rm -v "$PWD":/p6 -w /p6/servicios/pagos golang:1.27.5-trixie sh -c 'go vet ./... && go test ./...'
```

En el clúster:

```bash
kubectl -n ticketera exec deploy/pagos -- /app/emisor -n 5                   # cinco compras aprobadas
kubectl -n ticketera exec deploy/pagos -- /app/emisor -monto 20000000        # rechazada
kubectl -n ticketera exec deploy/pagos -- /app/emisor -prefijo falla-cobro-x-  # termina en la DLQ
kubectl -n ticketera exec deploy/pagos -- /app/cobros resumen                # registro de cobros
```
