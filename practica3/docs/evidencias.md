# Evidencias del consumidor de pagos

Consolidado de la evidencia del consumidor de pagos (T17 a T24). Cada fila dice cómo se obtiene, dónde
queda y su estado. **Un resultado se anota solo después de ejecutarlo**, con la fecha, el commit y la
carpeta de `evidence/` que lo respalda. Estados: **Pendiente** (no se ha ejecutado), **Cumple**, **No cumple**.

Última actualización: 2026-12-15.

## 1. Verificaciones locales

| # | Qué | Cómo | Estado | Resultado |
|---|---|---|---|---|
| L1 | Formato y sintaxis de todo el código Go | `gofmt -l consumer/` | Cumple (2026-12-14) | Sin archivos pendientes de formato; todos los `.go` se analizan sin errores de sintaxis. No verifica tipos |
| L2 | Sintaxis de los scripts nuevos | `bash -n scripts/test-duplicates.sh scripts/test-dlq.sh scripts/lib/pagos.sh` | Cumple (2026-12-14) | Sin errores. No los ejecuta |
| L3 | `ordenId` del consumidor = `ordenId` del productor | Cálculo manual con `md5sum` de `"orden:idem-fixture-0001"` y `-0002`, con versión 3 y variante IETF | Cumple (cálculo manual, sin ejecutar código Go) | Coincide con los fixtures: `32b724c4-6d8c-34c2-9956-92d58b8418ff` y `9653e098-6060-32fc-ba6d-9e06276ecedc`. La prueba `TestOrdenIDParaCoincideConLosFixturesDelProductor` lo repite |
| L4 | Compilación y análisis estático | `cd consumer && go vet ./...` en `golang:1.27.5-trixie` (contenedor con 1800 MB, `GOFLAGS=-p=1`) | Cumple (2026-12-14, commit `95507cc`) | `=== VET_OK ===`: sin advertencias |
| L5 | Pruebas unitarias | `cd consumer && go test -count=1 ./...` en el mismo contenedor | Cumple (2026-12-14, commit `95507cc`) | `ok` en los 10 paquetes con pruebas: `cmd/cobros`, `codec`, `config`, `eventos`, `idempotencia`, `ledger` (2,8 s), `pasarela`, `procesador` (0,25 s), `registro` y `salud`. `cmd/consumidor` e `internal/consumidor` no tienen pruebas unitarias (se prueban en el clúster) |
| L6 | Escenarios de caída y duplicados (unitarios) | Incluidos en L5 (`internal/procesador`) | Cumple (2026-12-14, commit `95507cc`) | Pasan todos los escenarios de la sección 3 |
| L7 | Imagen del consumidor | `infra/install.sh` la construye con `consumer/Dockerfile` y la carga en kind | Cumple (2026-12-15) | Construida y desplegada: `consumidor-pagos` llegó a `1/1 Running` con las sondas `/healthz`, sin reinicios |

## 2. Pruebas en el clúster (kind, namespace `ticketera-p3`)

Requieren la infraestructura de I1 (Kafka, Apicurio, Redis, PVC `pagos-ledger`), los esquemas registrados
por la instalación, el productor (I2) y el Deployment `consumidor-pagos` con la imagen L7.

| # | Requisito del enunciado | Cómo | Evidencia | Estado |
|---|---|---|---|---|
| K1 | 100 publicaciones del mismo evento → exactamente un cobro | Cada ronda de K2 a K4 publica 100 veces el mismo evento | `evidence/duplicates/20261215-093838/` | Cumple (2026-12-15): en las 3 rondas, 100 envíos confirmados con `acks=all`, 1 cobro, 1 `PagoProcesado` con el pagoId del registro y nada en la DLQ |
| K2 | Caída antes de cobrar → un cobro al volver | `scripts/test-duplicates.sh` (ronda `antes-de-cobro`) | `evidence/duplicates/20261215-093838/antes-de-cobro/` | Cumple (2026-12-15): detenido con el offset de `ordenes.creadas-1` en 100 (primer duplicado en 100); tras el SIGKILL, offset 200, 1 cobro (`pago-82737ff8-…`), 1 `PagoProcesado` |
| K3 | Caída después de cobrar y antes del offset → sin segundo cobro | `scripts/test-duplicates.sh` (ronda `despues-de-cobro`) | `evidence/duplicates/20261215-093838/despues-de-cobro/` | Cumple (2026-12-15): detenido sin offset confirmado en `ordenes.creadas-2` (primer duplicado en 0); tras el SIGKILL, offset 100, 1 cobro (`pago-d5ba95fa-…`), 1 `PagoProcesado` |
| K4 | Reinicio antes del commit → el duplicado se ignora | `scripts/test-duplicates.sh` (ronda `antes-de-commit`) | `evidence/duplicates/20261215-093838/antes-de-commit/` | Cumple (2026-12-15): detenido con el offset de `ordenes.creadas-2` en 100 (primer duplicado en 100); tras el SIGKILL, offset 200, 1 cobro (`pago-4eeb7d9f-…`), 1 `PagoProcesado` |
| K5 | Redis sin la clave → el registro impide el segundo cobro | `scripts/test-duplicates.sh --punto despues-de-cobro --borrar-redis` | `evidence/duplicates/20261215-110528/` | Cumple (2026-12-15): 100 publicaciones; con el consumidor detenido después de cobrar se borró la clave (`DEL` = 1) y se mató el pod. El pod nuevo dejó 1 cobro y 1 `PagoProcesado` con `pago-5affe374…`, nada en la DLQ, Redis otra vez en `COMPLETADO` (TTL 86342 s) y el offset de `ordenes.creadas-0` en 106. También lo cubre `TestClaveBorradaDeRedisNoCobraOtraVez` |
| K6 | 3 fallas del cobro → DLQ con ACK antes del commit | `scripts/test-dlq.sh` (3 publicaciones de la misma orden) | `evidence/dlq/20261215-094317/` | Cumple (2026-12-15): 1 `OrdenDLQ` `COBRO_FALLIDO`, 3 intentos en el registro y en el log, 0 cobros, 0 `PagoProcesado`, Redis `EN_DLQ`, grupo sin pendientes; los 2 duplicados se ignoraron |
| K7 | Evento v2 leído con el lector v1 sin reiniciar el consumidor, y rechazo del incompatible | `scripts/schema-evolution.sh` (I2) | `evidence/schema-evolution/20261215-094518/` | Cumple (2026-12-15): evento v1 (id 1) y v2 (id 4) procesados con 1 `PagoProcesado` cada uno y nada en la DLQ, mismo pod con 0 reinicios; el incompatible recibió HTTP 409 y la última versión siguió siendo la 2 |
| K8 | Clave en Redis con `EX 86400` | `redis.txt` de cada ronda de K2 a K4 | `evidence/duplicates/20261215-093838/*/redis.txt` | Cumple (2026-12-15): `COMPLETADO\|ordenId\|huella` con TTL 86339, 86332 y 86338 s |
| K9 | `enable.auto.commit = false` y commit manual | Log de arranque y `grupo-en-failpoint.txt` de K2 a K4 | `evidence/duplicates/20261215-093838/*/` | Cumple (2026-12-15): el log de arranque de cada pod dice `"enableAutoCommit":false`; con el consumidor detenido el offset no avanzó, y solo avanzó al terminar |

Las corridas de K1 a K4 y K6 a K9 usaron el commit `1541ed0` (PR #24) más dos correcciones de los scripts de
prueba, sin cambios en el consumidor: `lag_total` ya no confunde una partición vacía con pendientes, y la
clave de `test-dlq.sh` es `falla-cobro-dlq-<fecha>` (con un dígito después del prefijo, la pasarela solo falla
esa cantidad de veces). Una corrida anterior falló por esos dos errores de los scripts; en ella el consumidor
también había registrado un solo cobro. K5 se corrió después, con el commit `a183965`, que ya incluye esas
correcciones.

Con `scripts/test-duplicates.sh` sin opciones se corren K2, K3 y K4 seguidas (100 publicaciones cada una).
Cada ronda deja: la publicación (`publicacion.json`), el log del pod que cayó, el grupo antes, durante y
después, el registro de cobros de la orden (`cobros-orden.json`), los `PagoProcesado` y la DLQ de la orden
y el valor y TTL en Redis. `resumen.txt` tiene una línea `[OK]` o `[FALLA]` por comprobación.

Para anotar un resultado: copiar las líneas de `resumen.txt` en la fila, con fecha, commit (`contexto.txt`)
y la ruta de la carpeta.

## 3. Escenarios cubiertos por las pruebas unitarias

`consumer/internal/procesador/procesador_test.go`, con el codec y el registro de cobros reales y Redis,
Kafka y el Registry simulados:

| Prueba | Escenario |
|---|---|
| `TestCaminoFeliz` | Un mensaje: un cobro, un `PagoProcesado` con clave `ordenId`, Redis `COMPLETADO`, commit, lease suelto |
| `TestCienDuplicadosUnSoloCobro` | 100 mensajes iguales: 1 cobro, 1 `PagoProcesado`, 100 commits, 99 duplicados ignorados |
| `TestCaidaDespuesDeCobrarYAntesDePublicar` | Caída tras cobrar, lease huérfano, reentrega: sin segundo cobro, 1 `PagoProcesado` |
| `TestCaidaAntesDelCommit` | Caída con todo hecho menos el commit: la reentrega se ignora, mismo `pagoId` |
| `TestCaidaAntesDeCobrar` | Caída con la clave reservada: un cobro al volver |
| `TestClaveBorradaDeRedisNoCobraOtraVez` | Redis pierde la clave: el registro impide el segundo cobro |
| `TestRegistroPerdidoConRedisCompletadoNoCobra` | Registro vacío y Redis `COMPLETADO`: no se cobra |
| `TestRedisCaidoNoCobraNiConfirma` | Redis caído: ni cobro, ni commit, ni DLQ; al volver, un cobro |
| `TestConflictoProduceDLQ` | Misma clave con otro monto o asiento: DLQ `CONFLICTO_IDEMPOTENCIA` |
| `TestTresFallasVanALaDLQ` | 3 fallas: DLQ `COBRO_FALLIDO` con `intentos = 3`, Redis `EN_DLQ`; el duplicado se ignora |
| `TestDosFallasYAprueba` | 2 fallas y aprobación al tercer intento |
| `TestLosIntentosSobrevivenAlReinicio` | Un reinicio entre fallas no da intentos nuevos |
| `TestFallaAlPublicarNoCobraOtraVez` | Kafka no confirma `PagoProcesado`: sin commit; al reintentar, sin segundo cobro |
| `TestFallaAlPublicarEnLaDLQ` | Kafka no confirma la DLQ: sin commit |
| `TestJSONSinEsquemaVaALaDLQ` | JSON sin cabecera: DLQ `DESERIALIZACION` con `payloadOriginal` |
| `TestEsquemaIncompatibleVaALaDLQ` | Escritor incompatible con el lector v1: DLQ |
| `TestRegistryCaidoSeReintentaSinDLQ` | Registry caído: se reintenta, sin DLQ |
| `TestOrdenInvalidaVaALaDLQ` | Monto 0 o clave Kafka distinta del `ordenId`: DLQ `VALIDACION` |
| `TestRechazoDeNegocioNoEsDLQ` | Monto sobre el máximo: `PagoProcesado RECHAZADO` |
| `TestOrdenEscritaConV2` | Evento v2 leído con v1; el mismo evento en v1 es duplicado |
| `TestCommitRechazadoNoEsError` | Kafka rechaza un commit: no es error; la reentrega se ignora |

No cubiertos por pruebas unitarias (se cubren en el clúster): los scripts Lua de Redis contra un Redis real
y el bucle de Kafka de `internal/consumidor` (poll, rebalanceo, commit real).
