# Decisiones del consumidor de pagos

Matriz de decisiones técnicas del consumidor de pagos (`consumer/`, integrante 3). El flujo está en
[`consumidor-idempotente.md`](consumidor-idempotente.md) y la secuencia en
[`diagramas/secuencia-consumidor.png`](diagramas/secuencia-consumidor.png) (fuente draw.io:
[`secuencia-consumidor.drawio`](diagramas/secuencia-consumidor.drawio)). Todas las decisiones están en
la versión desplegada y probada en el clúster ([`evidencias.md`](evidencias.md)).

## Preguntas que el diseño debe responder

### ¿Por qué la clave de los mensajes es el id de la orden?

Kafka asigna la partición por la clave (hash murmur2 en el cliente Java y en franz-go). Con
`clave = ordenId`:

1. **Todos los eventos de una orden caen en la misma partición**, incluidos los duplicados: los 100
   mensajes de la prueba quedan en una sola partición, en orden. Dentro del grupo `pagos` una partición la
   lee un solo consumidor a la vez y este procesa sus mensajes de uno en uno, así que dos duplicados de la
   misma orden **no se procesan en paralelo**. Redis y el registro de cobros siguen siendo necesarios
   (reentregas tras caídas, ventanas de rebalanceo), pero el caso normal no compite por la misma clave.
2. **El orden por orden se conserva**: si en el futuro hubiera más eventos de una orden (cancelación,
   reembolso), llegarían en el orden en que se escribieron.
3. **`ordenId` se deriva de `idempotencyKey`** (UUID v3 de `"orden:" + clave`, decisión C2 de
   `contratos.md`): un cliente que reintenta `CrearOrden` produce la misma clave Kafka y la misma
   partición. La clave Kafka, la reserva en Redis y la fila del registro identifican lo mismo.
4. `PagoProcesado` y `OrdenDLQ` usan la misma clave, así que el resultado queda en la partición del mismo
   número en `pagos.procesados` (los dos tópicos tienen 3 particiones) y quien los consuma puede
   relacionarlos por clave.

Alternativas descartadas: sin clave o clave aleatoria (los duplicados se repartirían entre particiones y se
procesarían en paralelo, y se perdería el orden); `eventoId` (un evento popular concentraría todas sus
ventas en una partición caliente); `idempotencyKey` (equivale a `ordenId` por la derivación 1 a 1, pero
expone en Kafka un valor que eligió el cliente y no es el identificador del dominio).

El consumidor además comprueba que la clave Kafka coincida con el `ordenId` del valor; si no, el mensaje va
a la DLQ como `VALIDACION`, porque la garantía anterior dependería de un productor mal configurado.

### ¿Qué pasa si el consumidor cae después de cobrar y antes de confirmar el offset?

El mensaje **se vuelve a entregar** (el offset no se confirmó y `enable.auto.commit = false`) y **no se
cobra otra vez**. Hay dos momentos posibles:

| Cae… | Qué hay al reiniciar | Qué hace el consumidor al recibirlo otra vez |
|---|---|---|
| Después de cobrar y **antes de publicar** `PagoProcesado` | Cobro en el registro con `publicado = false`; Redis `EN_PROCESO`; lease huérfano | Espera a que el lease venza (≤ 30 s), toma uno nuevo, encuentra el cobro en el registro y publica el `PagoProcesado` **guardado** (mismo `pagoId`, mismos datos), lo marca publicado, deja Redis en `COMPLETADO` y hace commit |
| Después de publicar y **antes del commit** | `PagoProcesado` en Kafka; registro `publicado = true`; Redis `COMPLETADO` | Ve `COMPLETADO`, lo confirma en el registro y lo trata como duplicado: no cobra, no publica y hace commit |

En el diagrama de secuencia, las dos notas rojas son esos dos momentos:

![Diagrama de secuencia del consumidor de pagos](diagramas/secuencia-consumidor.png)

Lo que lo hace posible: el cobro y su registro son una sola transacción de bbolt confirmada con fsync
**antes** de publicar nada, y el registro guarda el `pagoId` y el resultado, así que el reenvío es idéntico.
Redis solo evita trabajo: si su clave desapareció mientras el pod estaba caído, la reserva se vuelve a
crear, pero el registro tiene el cobro y no se cobra otra vez.

Casos límite:

- Si cae **durante** la transacción del cobro, la transacción no se confirma: el cobro simulado no existió
  y se intenta de nuevo (una sola vez, porque el intento siguiente sí se registra).
- Si Kafka escribió el `PagoProcesado` pero la confirmación no llegó, el reenvío produce un segundo
  `PagoProcesado` con el **mismo `pagoId`**: el cobro no se repite, el aviso sí puede repetirse. Por eso
  los consumidores de `pagos.procesados` deben deduplicar por `pagoId`.
- Con una pasarela real, el cobro externo no forma parte de la transacción local: habría que enviarle el
  `ordenId` como clave de idempotencia y consultar su estado al recuperar (sección 5 de
  `consumidor-idempotente.md`).

Cómo se demuestra: las pruebas `TestCaidaDespuesDeCobrarYAntesDePublicar` y `TestCaidaAntesDelCommit`
(`consumer/internal/procesador`) y las rondas `despues-de-cobro` y `antes-de-commit` de
`scripts/test-duplicates.sh`, que mata el pod con `--grace-period=0 --force` en ese punto. Resultados en
[`evidencias.md`](evidencias.md).

## Matriz

| # | Tema | Opciones | Elegida | Por qué | Costo o riesgo |
|---|---|---|---|---|---|
| D1 | Clave Kafka | sin clave, `eventoId`, `idempotencyKey`, `ordenId` | `ordenId` | Ver primera pregunta | Una orden no se reparte entre particiones (no hace falta) |
| D2 | Cuándo confirmar el offset | auto-commit; commit al recibir; commit al final | Manual, por partición, después del ACK del resultado o de la DLQ | Un mensaje sin resultado nunca queda confirmado | Al menos una vez: obliga a la idempotencia de D3 y D4 |
| D3 | Reserva en Redis | solo `EN_PROCESO` con 24 h; reserva + lease corto | `SET NX EX 86400` de la clave + lease `SET NX PX 30000` con token y scripts Lua (comparar y cambiar) | El enunciado fija la clave de 24 h; el lease permite recuperar una caída en segundos sin esperar 24 h, y el token impide que un proceso viejo pise a otro | Un lease huérfano retrasa hasta 30 s la orden afectada |
| D4 | Prueba durable del cobro | solo Redis; SQLite; PostgreSQL; bbolt | **bbolt** en el PVC `pagos-ledger` | Transacciones ACID con fsync, Go puro (imagen distroless estática, sin cgo), compila con poca memoria, un archivo en el volumen que ya define la infraestructura. SQLite en Go puro (modernc) se descartó porque su compilación agotó la memoria de la máquina de desarrollo; con cgo (mattn) no cabe en la imagen estática. PostgreSQL agregaría otro servicio | Un solo proceso escritor (bloqueo de archivo): una réplica. Si el equipo prefiere SQLite o una base compartida, solo cambia `internal/ledger` |
| D5 | Fuente de verdad ante desacuerdo | Redis; registro | Registro de cobros | Redis puede perder claves (TTL, borrado, reinicio); el registro está en un volumen con fsync | Si se pierde el volumen con Redis en `COMPLETADO`, se prefiere **no cobrar** (y registrar el error) antes que cobrar dos veces |
| D6 | Misma clave con otros datos | ignorar; sobrescribir; DLQ | DLQ `CONFLICTO_IDEMPOTENCIA`, sin tocar el cobro | Dos compras distintas con la misma clave no deben fundirse ni duplicarse; la huella usa `ordenId`, `eventoId`, `asiento`, `monto`, `moneda` (`contratos.md`) | Un cliente que reusa claves ve su segunda compra en la DLQ |
| D7 | Errores transitorios (Redis, Registry, Kafka, lease ocupado) | saltar el mensaje; DLQ; reintentar el mismo | Reintentar el mismo mensaje con espera creciente (0,5 s a 5 s), sin commit | Saltarlo perdería el pago; la DLQ es para lo que nunca funcionará | Una dependencia caída detiene la partición hasta que vuelve (visible como lag y en `/estado`) |
| D8 | Errores permanentes (sin cabecera, id inexistente, esquema incompatible, cuerpo roto, orden inválida) | reintentar; descartar; DLQ | DLQ inmediata (`intentos = 1`) con `payloadOriginal`, y commit | Reintentar no los arregla y bloquearía la partición | Hay que revisar la DLQ |
| D9 | Fallas del cobro | reintento infinito; N intentos y DLQ | 3 intentos con espera n × 1 s, **contados en el registro**; luego DLQ `COBRO_FALLIDO` con ACK antes del commit | Lo pide el enunciado; contarlos en el registro evita que un reinicio regale 3 intentos nuevos | Una orden en la DLQ no se reintenta sola: un duplicado se ignora |
| D10 | Rechazo de negocio (monto sobre el máximo) | DLQ; `PagoProcesado RECHAZADO` | `PagoProcesado` con `estado = RECHAZADO` y `motivo` | Es un resultado válido, no un error técnico (A4 de `schemas/README.md`) | — |
| D11 | Lectura de esquemas | un esquema fijo; lector v1 + escritor por id | Lector v1 y resolución contra el escritor que indica la cabecera; ids cacheados; sin autorregistro | Sigue leyendo cuando el productor pasa a v2 (BACKWARD) y falla claro ante un incompatible | Necesita el Registry al ver un id nuevo; si no responde, se reintenta (D7) |
| D12 | Cliente de Kafka | confluent-kafka-go (cgo); segmentio/kafka-go; franz-go | franz-go | Go puro, commit por registro con leader epoch, `BlockRebalanceOnPoll` para no perder particiones a mitad de un poll, productor idempotente con `acks=all` | — |
| D13 | Concurrencia | un worker por partición; secuencial | Secuencial: una partición a la vez, un mensaje a la vez | Con una réplica y 3 particiones el volumen es bajo; simplifica la garantía de orden y de commit | Menor rendimiento; escalar requiere D4 compartido |
| D14 | Réplicas | 1; varias | 1 réplica, estrategia `Recreate` | El registro es de un solo escritor; `Recreate` evita dos pods en el cambio de versión | Sin alta disponibilidad: durante un reinicio no se procesa (el lag se recupera al volver) |
| D15 | Failpoints de laboratorio | `os.Exit` en el punto; detenerse y que el script mate el pod | Detenerse sin commit, anotar en el registro y escribir `FAILPOINT alcanzado`; el script mata el pod con `--force`. Una vez por clave y punto | Reproduce una caída real (SIGKILL) en un momento exacto, sin bucles de reinicio, y deja evidencia | Deshabilitado por defecto; solo para el namespace de laboratorio |
| D16 | Consulta del registro | abrir el archivo desde otro proceso; HTTP | `/app/cobros` pregunta al consumidor por HTTP; `--ledger` solo con el consumidor detenido | bbolt bloquea el archivo para un único proceso | La consulta depende de que el consumidor esté vivo |

## Estado de los acuerdos con el equipo

| Tema | Quién | Estado |
|---|---|---|
| A1 y A4 de `schemas/README.md` (formato Confluent y campos de `PagoProcesado` / `OrdenDLQ`) | Integrante 3, con 1 y 2 | Resuelto. Las pruebas del codec escriben exactamente los bytes de los fixtures (`go test`, 2026-12-14), y en el clúster el consumidor leyó órdenes v1 (id 1) y v2 (id 4) del Apicurio y publicó sus `PagoProcesado` (K7 y las pruebas de duplicados y DLQ de `evidencias.md`) |
| Registro de `PagoProcesado` y `OrdenDLQ` en la instalación (el consumidor no registra) | Integrante 1 | Resuelto: `infra/install.sh` (paso e) los registra con BACKWARD |
| Manifiesto del consumidor | Integrante 1 | Resuelto: `infra/apps/consumidor-pagos.yaml`. El consumidor expone `GET /healthz`, la ruta de sus sondas según `config-p3.md` |
| Variables propias del consumidor (`LEASE_PROCESAMIENTO`, `COBRO_*`, `PAGOS_FAILPOINT*`, `ESQUEMAS_DIR`) | Integrante 3 | Resuelto sin cambiar `config-p3.md`: tienen valores por defecto y están documentadas en `consumer/README.md`; las pruebas de laboratorio las cambian con `kubectl set env` |
| D4 bbolt en lugar de SQLite | Equipo | Resuelto: es el registro de cobros de la versión entregada, en el PVC `pagos-ledger`, y respaldó las pruebas de duplicados y DLQ en el clúster |
