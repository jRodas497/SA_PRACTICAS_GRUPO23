# Contrato gRPC de CrearOrden

Estado: **acordado por el equipo**. Los cambios se acuerdan en un PR.

Fuente: [`proto/orden.proto`](../proto/orden.proto). El contrato Avro está en [`schemas/README.md`](../schemas/README.md).

## Servicio

| Dato | Valor |
|---|---|
| Paquete | `ticketera.v1` |
| Servicio | `OrdenesService` |
| Método | `CrearOrden(CrearOrdenRequest) returns (CrearOrdenResponse)` |
| Puerto del Service en Kubernetes | 50051 (lo fija `docs/config-p3.md`) |
| Autenticación | ninguna en esta práctica |

`CrearOrden` valida la solicitud, arma el evento `OrdenCreada` y lo publica en `ordenes.creadas`.
Responde **solo después** de que Kafka confirma la escritura con `acks=all`. No cobra ni espera el cobro:
el resultado del pago lo publica el consumidor de Pagos en `pagos.procesados`.

## Solicitud y validación

Si algún campo no cumple su regla, la respuesta es `INVALID_ARGUMENT` con un mensaje que lista
cada campo inválido, por ejemplo `monto: debe ser mayor que 0; moneda: debe tener 3 letras mayúsculas`.
No se publica nada.

| Campo | Tipo | Regla |
|---|---|---|
| `evento_id` | string | 1 a 64 caracteres `A-Z a-z 0-9 - _`. Es el concierto o partido, no el id del mensaje |
| `asiento` | string | 1 a 32 caracteres `A-Z 0-9 -`. Asiento numerado, por ejemplo `NORTE-F05-12` |
| `monto` | int64 | Mayor que 0. En centavos: `35000` con `GTQ` son Q350.00 |
| `moneda` | string | Exactamente 3 letras mayúsculas (formato ISO 4217), por ejemplo `GTQ` |
| `idempotency_key` | string | 8 a 128 caracteres `A-Z a-z 0-9 - _`. La genera el cliente; se recomienda un UUID |
| `metodo_pago` | optional string | Si viene: 1 a 32 caracteres `A-Z _`, por ejemplo `TARJETA`. Solo se publica con OrdenCreada v2 |

El servicio no quita espacios ni cambia mayúsculas: un valor con espacios es inválido.

## Respuesta

| Campo | Significado |
|---|---|
| `orden_id` | UUID de la orden; es la clave Kafka del evento ([particionamiento](particionamiento.md)) |
| `estado` | `ESTADO_ORDEN_PENDIENTE_PAGO`: el evento quedó escrito; el pago está pendiente |
| `fecha` | Fecha del evento, ISO 8601 en UTC con milisegundos (`2026-12-13T18:00:00.000Z`) |
| `topico`, `particion`, `offset` | Dónde quedó escrito el evento, para seguirlo en las pruebas |
| `version_esquema` | `1` o `2`: versión de OrdenCreada con la que se escribió |

## Errores

| Código | Cuándo | Qué hace el cliente |
|---|---|---|
| `INVALID_ARGUMENT` | Un campo no cumple la tabla de validación | Corregir la solicitud; reintentar no sirve |
| `UNAVAILABLE` | Kafka no confirmó la escritura antes del tiempo límite o devolvió error | Reintentar con la **misma** `idempotency_key` |
| `FAILED_PRECONDITION` | El esquema de OrdenCreada no está registrado en el Registry | Avisar a quien opera la plataforma |

Con `UNAVAILABLE` el evento **pudo** quedar escrito aunque la confirmación no llegó. Por eso el
reintento usa la misma clave: genera el mismo `orden_id` y el consumidor de Pagos cobra una sola vez.

## orden_id determinista

`orden_id` no es aleatorio. Se deriva de la clave de idempotencia:

```text
orden_id = UUID versión 3 (nombre) de "orden:" + idempotency_key
```

En Java es `UUID.nameUUIDFromBytes(("orden:" + clave).getBytes(UTF_8))`. Ejemplo:
`idem-fixture-0001` → `32b724c4-6d8c-34c2-9956-92d58b8418ff`.

Consecuencias:

- Un cliente que reintenta con la misma clave obtiene el mismo `orden_id`, la misma clave Kafka y la
  misma partición; no se crean dos órdenes.
- Dos clientes que usen la misma clave para compras distintas chocan. El productor no guarda estado y
  no puede detectarlo; el consumidor de Pagos sí lo detecta al comparar los datos de la orden con los
  que ya registró para esa clave.
- `fecha` cambia en cada llamada, así que dos llamadas con la misma clave no son byte a byte iguales.
  La comparación de datos del consumidor usa `ordenId`, `eventoId`, `asiento`, `monto` y `moneda`,
  no `fecha`.

## Ejemplo con grpcurl

```bash
grpcurl -plaintext -emit-defaults -d '{
  "evento_id": "EVT-ESTADIO-0001",
  "asiento": "NORTE-F05-12",
  "monto": 35000,
  "moneda": "GTQ",
  "idempotency_key": "idem-fixture-0001"
}' localhost:50051 ticketera.v1.OrdenesService/CrearOrden
```

Si el servidor no tiene reflexión activa, agregar `-import-path proto -proto orden.proto`.

Respuesta esperada. `fecha` y `offset` dependen de la llamada. `particion` depende solo del `orden_id` y
del número de particiones del tópico: con las 3 de `ordenes.creadas`, esta orden cae siempre en la 1.

```json
{
  "ordenId": "32b724c4-6d8c-34c2-9956-92d58b8418ff",
  "estado": "ESTADO_ORDEN_PENDIENTE_PAGO",
  "fecha": "2026-12-13T18:00:00.000Z",
  "topico": "ordenes.creadas",
  "particion": 1,
  "offset": "0",
  "versionEsquema": 1
}
```

`grpcurl` muestra los `int64` como texto (`"offset": "0"`); así lo define el mapeo JSON de protobuf. Ese
mapeo también omite los campos que tienen su valor por defecto: sin `-emit-defaults`, una orden en la
partición 0 o en el offset 0 llega sin `particion` o sin `offset`.

## Decisiones acordadas

| Id | Decisión | Dónde se aplica |
|---|---|---|
| C1 | Paquete `ticketera.v1`, servicio `OrdenesService`, puerto 50051 | `proto/`, `infra/apps/configuracion.yaml` y `infra/apps/productor-ordenes.yaml` |
| C2 | `orden_id` determinista a partir de `idempotency_key` | Productor y fixtures; el consumidor lo usa en la huella de idempotencia |
| C3 | `monto` en centavos como entero y `moneda` aparte | Contrato gRPC y esquemas Avro |
| C4 | Sin autenticación en esta práctica | Productor y manifiestos |
| C5 | `ordenId` como clave Kafka en los tres tópicos | Productor y consumidor; razones en [decisiones.md](decisiones.md) y límites en [particionamiento.md](particionamiento.md) |
