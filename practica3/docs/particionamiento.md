# Particionamiento y orden de los eventos

Los tres tópicos usan el `ordenId` como clave Kafka (la DLQ reutiliza la clave del mensaje original). Este
documento explica qué queda en orden con esa clave, qué no, y qué pasa si cambia el número de particiones.
La razón de elegir `ordenId` está en [decisiones.md](decisiones.md#por-qué-la-clave-de-los-mensajes-es-el-id-de-la-orden).

## Cómo se elige la partición

La clave viaja como texto UTF-8, sin Avro. El productor (Java) y el consumidor (franz-go) calculan la
partición igual: murmur2 de los bytes de la clave, módulo el número de particiones del tópico. Ninguno de los
dos configura otro particionador.

| Tópico | Particiones | Valor (subject) | Escribe | Lee |
|---|---|---|---|---|
| `ordenes.creadas` | 3 | `OrdenCreada` v1 o v2 (`ordenes.creadas-value`) | Productor y herramienta de duplicados | Consumidor de pagos, grupo `pagos` |
| `pagos.procesados` | 3 | `PagoProcesado` (`pagos.procesados-value`) | Consumidor de pagos | Scripts de prueba |
| `ordenes.dlq` | 1 | `OrdenDLQ` (`ordenes.dlq-value`) | Consumidor de pagos | Quien revisa las fallas |

Como `ordenes.creadas` y `pagos.procesados` tienen las mismas 3 particiones, el pago de una orden queda en
el mismo número de partición que la orden.

## Qué queda en orden y qué no

| Caso | ¿Se garantiza el orden? | Por qué |
|---|---|---|
| Reintentos de una misma orden (misma `idempotency_key`) y las copias de la prueba de duplicados | Sí | Mismo `ordenId`, misma partición; el consumidor las recibe una tras otra |
| Órdenes distintas | No | Pueden caer en particiones distintas, y entre particiones Kafka no guarda orden |
| Dos órdenes por el mismo asiento con claves distintas | No | Tienen `ordenId` distinto. El productor no reserva asientos; eso queda fuera de esta práctica |
| Una orden en `ordenes.creadas` y su `PagoProcesado` | Por causa, no por Kafka | El pago se publica después de leer la orden; son tópicos distintos |

## Qué hace el productor para no desordenar

`ConfiguracionProductor` fija `enable.idempotence=true`, `acks=all`, reintentos ilimitados dentro de
`delivery.timeout.ms` y `max.in.flight.requests.per.connection=5`.

- Con idempotencia, el broker numera los lotes de cada productor por partición. Un lote reintentado no
  se escribe dos veces ni queda detrás de uno posterior. Hasta 5 solicitudes en vuelo, Kafka conserva
  el orden.
- Sin idempotencia y con más de una solicitud en vuelo, un lote que falla y se reintenta puede quedar
  escrito después del siguiente.
- Esa idempotencia cubre los reintentos internos del cliente Kafka. Cuando el cliente gRPC repite
  `CrearOrden`, se escribe un registro nuevo con la misma clave, y el consumidor lo descarta con Redis y el
  registro de cobros.

## Límites

1. **Cambiar el número de particiones mueve claves.** Strimzi solo deja aumentar las particiones de un
   `KafkaTopic`. Al aumentarlas cambia el módulo, así que los eventos nuevos de una orden pueden caer en
   otra partición que los viejos. Con el particionador de kafka-clients 4.4.0, sobre 10 000 `ordenId`:
   pasar de 3 a 6 particiones movió 5025, y de 3 a 4 movió 7572. La orden de `idem-fixture-0002` pasa de
   la partición 0 a la 3. Por eso las particiones quedan fijas en 3 mientras haya tráfico.
2. **El paralelismo tiene techo.** En el grupo `pagos` puede haber como mucho 3 consumidores activos,
   uno por partición. El consumidor corre con una réplica (el registro de cobros admite un solo
   escritor), así que ese pod lee las 3 particiones.
3. **Reiniciar o rebalancear repite mensajes.** Lo leído y no confirmado (sin commit) se vuelve a
   entregar, en el mismo orden dentro de su partición. Los cobros dobles los evita la idempotencia del
   consumidor; el orden no la reemplaza.
4. **Una clave caliente carga una sola partición.** Cada orden tiene pocos eventos, así que no pasa en
   uso normal. La prueba de duplicados lo provoca a propósito: 100 registros en una partición.
5. **La DLQ tiene una partición.** Las fallas quedan en el orden en que llegaron. Con poco volumen
   alcanza, y la clave `ordenId` permite buscar las de una orden.

## Cómo se comprueba

**Sin clúster**, desde `producer/`: `mvn test -Dtest=ParticionPorClaveTest`. Publica con `PublicadorKafka`
y el cálculo de partición del productor Java: con 3 particiones, la orden de `idem-fixture-0001`
(`32b724c4-…`) cae en la 1 y la de `idem-fixture-0002` (`9653e098-…`) en la 0; con 6 particiones, la
segunda pasa a la 3.

**En el clúster**, con las corridas del 2026-12-15. La partición calculada con kafka-clients 4.4.0 coincide
con la observada en las 7 órdenes. Donde hay `PagoProcesado` en el log guardado, su partición es la misma:

| Orden | Calculada | En `ordenes.creadas` | En `pagos.procesados` | Evidencia |
|---|---|---|---|---|
| `2fd9f764-…` | 0 | 0 (100 copias) | 0 | [`duplicates/20261215-110528`](../evidence/duplicates/20261215-110528/) |
| `e67548c7-…` | 1 | 1 (100 copias) | 1 | [`duplicates/20261215-093838/antes-de-cobro`](../evidence/duplicates/20261215-093838/antes-de-cobro/) |
| `9808c1a6-…` | 2 | 2 (100 copias) | 2 | [`duplicates/20261215-093838/despues-de-cobro`](../evidence/duplicates/20261215-093838/despues-de-cobro/) |
| `be18ade8-…` | 2 | 2 (100 copias) | — | [`duplicates/20261215-093838/antes-de-commit`](../evidence/duplicates/20261215-093838/antes-de-commit/) |
| `d180b2ba-…` | 0 | 0 (3 copias) | Sin pago: fue a la DLQ | [`dlq/20261215-094317`](../evidence/dlq/20261215-094317/) |
| `bed5947a-…` (v1) | 1 | 1 | — | [`schema-evolution/20261215-094518`](../evidence/schema-evolution/20261215-094518/) |
| `643d6e14-…` (v2) | 1 | 1 | — | [`schema-evolution/20261215-094518`](../evidence/schema-evolution/20261215-094518/) |
