# Consumidor de pagos idempotente

Cómo el consumidor de pagos (`consumer/`) cobra cada orden una sola vez aunque Kafka entregue el mismo
evento muchas veces o el pod caiga a mitad del procesamiento. El diagrama de secuencia está en la sección 3
(fuente editable en draw.io: [`diagramas/secuencia-consumidor.drawio`](diagramas/secuencia-consumidor.drawio))
y las decisiones, en [`decisiones.md`](decisiones.md).

## 1. Garantía

Kafka entrega **al menos una vez**: un mensaje sin commit se vuelve a entregar después de una caída o un
rebalanceo, y el productor puede publicar el mismo evento varias veces (la prueba publica 100). El
consumidor convierte eso en **un cobro por orden** con tres piezas:

| Pieza | Dónde | Qué garantiza |
|---|---|---|
| Commit manual | Kafka, grupo `pagos` | El offset avanza solo cuando el resultado está publicado con `acks=all` (o en la DLQ con ACK). Lo pendiente se reentrega |
| Reserva y lease | Redis | Evita trabajo repetido y que dos procesos trabajen la misma clave a la vez |
| Registro de cobros | bbolt en el volumen `pagos-ledger` | Prueba durable: una orden tiene a lo sumo un cobro. Si Redis pierde la clave, el registro impide el segundo cobro |

Lo que **no** se garantiza es que `PagoProcesado` se publique exactamente una vez en todos los casos: si
Kafka escribe el mensaje pero la confirmación no llega (por ejemplo, el broker se reinicia en ese momento),
el reenvío produce un segundo `PagoProcesado` **con el mismo `pagoId`**. Quien consuma `pagos.procesados`
debe deduplicar por `pagoId` (o por `ordenId`). El cobro, en cambio, no se repite.

## 2. Claves y valores

| Clave | Valor | Vida |
|---|---|---|
| `pagos:idempotency:<idempotencyKey>` | `ESTADO\|ordenId\|huella` | `SET NX EX 86400`; los cambios de estado conservan el TTL (`KEEPTTL`) |
| `pagos:lease:<idempotencyKey>` | token del proceso (`<pod>-<16 hex>`) | `SET NX PX` con `LEASE_PROCESAMIENTO` (30 s); se renueva antes de cada paso largo y se suelta con comparación del token |

- `idempotencyKey` es la del evento (la genera quien llama a `CrearOrden`); `ordenId` se deriva de ella
  (`UUID v3` de `"orden:" + clave`, `docs/contratos.md`), así que dos eventos con la misma clave tienen el
  mismo `ordenId`, que también es la **clave Kafka**.
- `huella` = SHA-256 de `ordenId`, `eventoId`, `asiento`, `monto` y `moneda`. No incluye `fecha` (cambia en
  cada reintento del cliente) ni `metodoPago` (el lector v1 no lo ve). Misma clave con otra huella es un
  conflicto de idempotencia y va a la DLQ, sin tocar el cobro existente.

Estados de la reserva:

| Estado | Significa |
|---|---|
| `EN_PROCESO` | Alguien empezó a procesar la clave. No prueba que haya o no cobro: puede ser un pod que cayó |
| `COMPLETADO` | `PagoProcesado` confirmado por Kafka |
| `EN_DLQ` | La orden se envió a la DLQ por fallas del cobro, con ACK |

Registro de cobros (`/data/ledger.db`): cubeta `cobros` (ordenId → cobro, con `pagoId`, estado, intento,
origen y `publicado`), índice único `claves` (idempotencyKey → ordenId), `fallos` (intentos fallidos y si
la orden terminó en la DLQ) y `failpoints` (activados en laboratorio).

## 3. Flujo de un mensaje

![Diagrama de secuencia del consumidor de pagos](diagramas/secuencia-consumidor.png)

Las notas rojas marcan las dos caídas "después de cobrar y antes del commit" que se explican en la sección 4.
Para cambiar el diagrama se edita
[`diagramas/secuencia-consumidor.drawio`](diagramas/secuencia-consumidor.drawio) con la extensión
Draw.io Integration de VS Code (o diagrams.net) y se vuelve a exportar `secuencia-consumidor.png`.

1. **Leer** el valor: cabecera `0x00` + id de esquema; el esquema escritor se pide al Registry por id y se
   resuelve contra el lector `OrdenCreada` v1. Sin cabecera, id inexistente, esquema incompatible o cuerpo
   roto → DLQ `DESERIALIZACION` + commit. Registry inalcanzable → error transitorio: se reintenta el mismo
   mensaje, sin DLQ ni commit.
2. **Validar** la orden (`docs/contratos.md`) y que la clave Kafka sea el `ordenId` → si no, DLQ `VALIDACION`.
3. **Reservar** `SET pagos:idempotency:<clave> EN_PROCESO|ordenId|huella NX EX 86400`.
   - Reservada: sigue.
   - Ya existía con otra huella: DLQ `CONFLICTO_IDEMPOTENCIA` + commit.
   - Ya existía `COMPLETADO` o `EN_DLQ`: se confirma en el registro de cobros. Si el registro tiene el
     resultado (cobro publicado, u orden en la DLQ), el mensaje es un **duplicado**: se ignora y se hace commit.
   - Ya existía `EN_PROCESO` (o el registro tiene algo a medias): sigue al paso 4 para terminar lo pendiente.
4. **Tomar el lease** `SET pagos:lease:<clave> <token> NX PX 30000`. Si otro proceso lo tiene, error
   transitorio: se reintenta el mismo mensaje hasta que se libere o venza.
5. **Revisar el registro** y, en una transacción de escritura de bbolt: si ya hay cobro, se usa ese; si la
   orden está en la DLQ, se cierra; si no, se llama a la pasarela con el número de intento y se guarda el
   cobro con `publicado = false` (o la falla). La transacción se confirma con fsync.
   - Falla técnica: se reintenta con espera n × `COBRO_PAUSA_REINTENTO`. Con 3 fallas (contadas en el
     registro, así que sobreviven a un reinicio) → DLQ `COBRO_FALLIDO` con `intentos = 3`, se marca en el
     registro, Redis `EN_DLQ` y commit.
   - `RECHAZADO` (monto sobre el máximo) es un resultado de negocio: se publica como `PagoProcesado`.
6. **Publicar** `PagoProcesado` (clave `ordenId`, `acks=all`, productor idempotente) con los datos guardados
   en el registro; con el ACK, `publicado = true`.
7. **Cerrar**: Redis `COMPLETADO` (o `EN_DLQ`) conservando el TTL, soltar el lease y **commit** del offset
   siguiente. Si Kafka rechaza el commit (rebalanceo), no es un error del mensaje: lo cubre el siguiente
   commit o la reentrega, que se ignora como duplicado.

Los mensajes de una partición se procesan en orden y de uno en uno. Si uno no se puede terminar, se
reintenta ese mismo con espera creciente (0,5 s a 5 s) y no se avanza: nunca se confirma un offset por
delante de uno pendiente.

## 4. Recuperación ante una caída

El pod puede morir en cualquier punto. Al volver (o al pasar la partición a otro proceso), Kafka reentrega
desde el último commit:

| Cae… | Queda | Al reentregarse |
|---|---|---|
| Antes de reservar | Nada | Se procesa como nuevo |
| Después de reservar, antes de cobrar (`antes-de-cobro`) | Redis `EN_PROCESO`, lease huérfano | Espera a que venza el lease (≤ 30 s), el registro no tiene cobro → cobra una vez |
| Durante la transacción del cobro | La transacción no se confirmó: ni cobro ni intento | Igual que el anterior |
| Después de cobrar, antes de publicar (`despues-de-cobro`) | Cobro en el registro, `publicado = false`; Redis `EN_PROCESO` | Toma el lease, encuentra el cobro y **no cobra otra vez**: publica el `PagoProcesado` guardado (mismo `pagoId`) y hace commit |
| Después de publicar, antes del commit (`antes-de-commit`) | Todo hecho menos el commit; Redis `COMPLETADO` | Duplicado: el registro confirma el resultado publicado; se ignora y se hace commit |
| Con Redis sin la clave (vencida, borrada o Redis sin datos) | — | La reserva se vuelve a crear, pero el registro tiene el cobro: no se cobra otra vez |
| Con el registro perdido y Redis `COMPLETADO` | — | No se cobra: se registra un error en el log para revisar el volumen y se ignora el mensaje |

## 5. Lo que este diseño no cubre

- **Pasarela real.** Aquí la pasarela es simulada y su "cobro" ocurre dentro de la transacción del
  registro: si el pod cae antes del fsync, el cobro no existió. Con una pasarela externa el cobro puede
  ocurrir y la confirmación perderse; para no cobrar dos veces habría que mandarle una clave de
  idempotencia propia (por ejemplo el `ordenId`) y consultar su estado al recuperar.
- **Más de una réplica.** El registro es un archivo de un solo escritor; escalar exigiría moverlo a una base
  compartida con restricción única por `ordenId`. Con una réplica, las tres particiones se procesan en el
  mismo pod, una a la vez.
- **Un mensaje que falla siempre de forma transitoria** (por ejemplo, Redis caído) detiene su partición
  hasta que se resuelva. Es intencional: saltarlo perdería el pago.
- **Volumen perdido.** Si se borran el PVC y Redis a la vez, se pierde la protección de las órdenes ya
  cobradas. El PVC vive en el nodo de kind (`docs/config-p3.md`).

## 6. Diagnóstico

```bash
NS="--context kind-ticketera-p3 -n ticketera-p3"
kubectl $NS logs deploy/consumidor-pagos | tail -50                     # log JSON
kubectl $NS exec deploy/consumidor-pagos -- /app/cobros resumen           # totales del registro
kubectl $NS exec deploy/consumidor-pagos -- /app/cobros orden --clave K   # una orden
kubectl $NS exec deploy/redis -c redis -- redis-cli GET pagos:idempotency:K
kubectl $NS exec deploy/redis -c redis -- redis-cli TTL pagos:idempotency:K
kubectl $NS exec ticketera-mixto-0 -c kafka -- /opt/kafka/bin/kafka-consumer-groups.sh \
  --bootstrap-server ticketera-kafka-bootstrap:9092 --describe --group pagos
```

| Síntoma | Causa probable |
|---|---|
| `/salud/listo` en 503 y log "no se pudo buscar en el Registry…" | La instalación no registró `PagoProcesado` u `OrdenDLQ`, o el Registry no responde |
| Log "otro proceso tiene el registro de cobros" en bucle | Hay dos pods del consumidor (estrategia distinta de `Recreate` o más de una réplica) |
| Lag que no baja y log "se reintenta el mismo sin confirmar su offset" | Error transitorio en ese mensaje: Redis, Registry o Kafka; o lease de un pod que cayó (se resuelve en ≤ 30 s) |
| `FAILPOINT alcanzado` | Failpoint de laboratorio armado; desarmar con `kubectl set env deployment/consumidor-pagos PAGOS_FAILPOINT- PAGOS_FAILPOINT_CLAVE-` |
| Log "Redis marca la clave como terminada pero el registro de cobros no la tiene" | Se perdió el volumen del registro; revisar el PVC `pagos-ledger` |
