# Evidencias del consumidor de pagos

Consolidado de la evidencia del consumidor de pagos (T17 a T24). Cada fila dice cómo se obtiene, dónde
queda y su estado. **Un resultado se anota solo después de ejecutarlo**, con la fecha, el commit y la
carpeta de `evidence/` que lo respalda. Estados: **Pendiente** (no se ha ejecutado), **Cumple**, **No cumple**.

Última actualización: 2026-12-14.

## 1. Verificaciones locales

| # | Qué | Cómo | Estado | Resultado |
|---|---|---|---|---|
| L1 | Formato y sintaxis de todo el código Go | `gofmt -l consumer/` | Cumple (2026-12-14) | Sin archivos pendientes de formato; todos los `.go` se analizan sin errores de sintaxis. No verifica tipos |
| L2 | Sintaxis de los scripts nuevos | `bash -n scripts/test-duplicates.sh scripts/test-dlq.sh scripts/lib/pagos.sh` | Cumple (2026-12-14) | Sin errores. No los ejecuta |
| L3 | `ordenId` del consumidor = `ordenId` del productor | Cálculo manual con `md5sum` de `"orden:idem-fixture-0001"` y `-0002`, con versión 3 y variante IETF | Cumple (cálculo manual, sin ejecutar código Go) | Coincide con los fixtures: `32b724c4-6d8c-34c2-9956-92d58b8418ff` y `9653e098-6060-32fc-ba6d-9e06276ecedc`. La prueba `TestOrdenIDParaCoincideConLosFixturesDelProductor` lo repite |
| L4 | Compilación y análisis estático | `cd consumer && go vet ./...` | **Pendiente** | No se pudo completar en la máquina de desarrollo: la compilación de las dependencias se quedó sin memoria dos veces (3,7 GB de RAM compartidos con otros servicios). Hay que correrlo en una máquina con ~1,5 GB libres o en CI |
| L5 | Pruebas unitarias | `cd consumer && go test ./...` | **Pendiente** | Escritas, no ejecutadas. Cubren configuración, eventos, codec con los fixtures de `schemas/`, cliente del Registry, registro de cobros, pasarela, salud, herramienta `cobros` y los escenarios del procesador (L6) |
| L6 | Escenarios de caída y duplicados (unitarios) | `go test ./internal/procesador -run 'Caida\|Duplicados\|Fallas\|Redis\|Conflicto' -v` | **Pendiente** | Ver la lista de escenarios en la sección 3 |
| L7 | Imagen del consumidor | `docker build -f consumer/Dockerfile -t ticketera/consumidor-pagos:dev .` (desde `practica3/`) | **Pendiente** | No construida, por la misma limitación de memoria que L4 |

## 2. Pruebas en el clúster (kind, namespace `ticketera-p3`)

Requieren la infraestructura de I1 (Kafka, Apicurio, Redis, PVC `pagos-ledger`), los esquemas registrados
por la instalación, el productor (I2) y el Deployment `consumidor-pagos` con la imagen L7.

| # | Requisito del enunciado | Cómo | Evidencia | Estado |
|---|---|---|---|---|
| K1 | 100 publicaciones del mismo evento → exactamente un cobro | `scripts/test-duplicates.sh --punto ninguno` | `evidence/duplicates/<fecha>/ninguno/` | **Pendiente** |
| K2 | Caída antes de cobrar → un cobro al volver | `scripts/test-duplicates.sh --punto antes-de-cobro` | `evidence/duplicates/<fecha>/antes-de-cobro/` | **Pendiente** |
| K3 | Caída después de cobrar y antes del offset → sin segundo cobro | `scripts/test-duplicates.sh --punto despues-de-cobro` | `evidence/duplicates/<fecha>/despues-de-cobro/` | **Pendiente** |
| K4 | Reinicio antes del commit → el duplicado se ignora | `scripts/test-duplicates.sh --punto antes-de-commit` | `evidence/duplicates/<fecha>/antes-de-commit/` | **Pendiente** |
| K5 | Redis sin la clave → el registro impide el segundo cobro | `scripts/test-duplicates.sh --punto despues-de-cobro --borrar-redis` | `evidence/duplicates/<fecha>/` | **Pendiente** |
| K6 | 3 fallas del cobro → DLQ con ACK antes del commit | `scripts/test-dlq.sh` | `evidence/dlq/<fecha>/` | **Pendiente** |
| K7 | Evento v2 leído con el lector v1 sin reiniciar el consumidor | `scripts/schema-evolution.sh` (I2) | `evidence/schema-evolution/<fecha>/` | **Pendiente** de la parte del consumidor |
| K8 | Clave en Redis con `EX 86400` | Lo revisan K1 a K5 (`redis.txt`: valor y TTL ≤ 86400) | — | **Pendiente** |
| K9 | `enable.auto.commit = false` y commit manual | Log de arranque (`"enableAutoCommit":false`) y `grupo-en-failpoint.txt` de K2 a K4 (el offset no avanza mientras el consumidor está detenido) | — | **Pendiente** |

Con `scripts/test-duplicates.sh` sin opciones se corren K2, K3 y K4 seguidas (100 publicaciones cada una).
Cada ronda deja: la publicación (`publicacion.json`), el log del pod que cayó, el grupo antes, durante y
después, el registro de cobros de la orden (`cobros-orden.json`), los `PagoProcesado` y la DLQ de la orden
y el valor y TTL en Redis. `resumen.txt` tiene una línea `[OK]` o `[FALLA]` por comprobación.

Para anotar un resultado: copiar las líneas de `resumen.txt` en la fila, con fecha, commit (`contexto.txt`)
y la ruta de la carpeta.

## 3. Escenarios cubiertos por las pruebas unitarias (pendientes de ejecutar)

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
