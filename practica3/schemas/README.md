# Esquemas Avro

Estado: **borrador para revisión del equipo** (H0). Esta carpeta es la única fuente de los esquemas:
el productor y el consumidor los leen de aquí, no guardan copias propias.

## Archivos

| Archivo | Tópico | Subject en el Registry | Quién lo registra |
|---|---|---|---|
| `OrdenCreada-v1.avsc` | `ordenes.creadas` | `ordenes.creadas-value` | La instalación |
| `OrdenCreada-v2.avsc` | `ordenes.creadas` | `ordenes.creadas-value` | `scripts/schema-evolution.sh` |
| `PagoProcesado.avsc` | `pagos.procesados` | `pagos.procesados-value` | La instalación |
| `OrdenDLQ.avsc` | `ordenes.dlq` | `ordenes.dlq-value` | La instalación |
| `incompatible/OrdenCreada-monto-string.avsc` | — | se intenta en `ordenes.creadas-value` | Nadie: existe para ver el rechazo |

- Todos los registros usan el namespace `ticketera.eventos`. El nombre completo
  (`ticketera.eventos.OrdenCreada`) no cambia entre versiones: si cambiara, Avro no podría resolver
  un esquema contra el otro.
- El subject sigue la estrategia por tópico (`<tópico>-value`). Un tipo tiene un solo subject; el
  cambio incompatible se intenta en el mismo subject, no en uno nuevo.
- La **clave** Kafka es el `ordenId` como texto UTF-8, sin Avro. Los **valores** (los eventos) siempre
  van en Avro registrado.
- El productor no registra esquemas por su cuenta (`auto.register.schemas=false`). Así, publicar no
  puede colar un esquema nuevo; registrar y fijar la regla BACKWARD lo hacen scripts.

## Formato en el cable

Se usa el formato de Confluent, que Apicurio entiende por su API compatible (`/apis/ccompat/v7`):

| Bytes | Contenido |
|---|---|
| 0 | Magic byte `0x00` |
| 1–4 | Id del esquema escritor, entero de 4 bytes big-endian. Lo asigna el Registry |
| 5… | Cuerpo Avro binario |

- El id es dinámico: depende del Registry y del orden de registro. Nadie lo escribe fijo en código ni
  en pruebas; el lector lo obtiene del mensaje y pide el esquema al Registry.
- Productor (Java): `KafkaAvroSerializer` de Confluent con `SCHEMA_REGISTRY_URL` apuntando a
  `/apis/ccompat/v7`. Consumidor (Go): un cliente de la misma API. No se mezclan los serializadores
  nativos de Apicurio (cabeceras Kafka o id de 8 bytes) con este formato.
- Comprobado en un Apicurio 3.3.6 local y desechable, solo con la API compatible: registrar v1 devuelve
  un id; `PUT /config/ordenes.creadas-value` fija BACKWARD; v2 se acepta; el esquema incompatible
  recibe `409` con `reader type: STRING not compatible with writer type: LONG at /fields/3/type`; y
  buscar un esquema ya registrado devuelve el mismo id aunque el JSON venga compacto o con las claves
  en otro orden. Con el serializador Java (T12), el cuerpo coincide con los fixtures y la cabecera lleva el
  id que asignó el Registry.
- Comprobado también en el Apicurio del clúster con `scripts/schema-evolution.sh`
  ([`evidence/schema-evolution/20261215-094518/`](../evidence/schema-evolution/20261215-094518/)): la
  regla efectiva es BACKWARD, v1 tiene el id 1 y v2 el id 4, la cabecera de cada mensaje lleva el id de
  su versión y el esquema incompatible recibe el mismo `409`.

## Tipos y reglas

| Campo | Tipo Avro | Regla |
|---|---|---|
| `ordenId`, `idempotencyKey`, `eventoId`, `asiento`, `pagoId` | `string` | No vacíos; reglas exactas en [`docs/contratos.md`](../docs/contratos.md) |
| `monto` | `long` | Centavos, mayor que 0 |
| `moneda` | `string` | 3 letras mayúsculas, ISO 4217 |
| `fecha` | `string` | ISO 8601 en UTC con milisegundos: `2026-12-13T18:00:00.000Z` |
| `metodoPago` (v2) | `["null","string"]`, default `null` | Opcional |
| `estado` (PagoProcesado) | `string` | `APROBADO` o `RECHAZADO` |

## Evolución

`OrdenCreada-v2` agrega `metodoPago` opcional con default `null`. Las dos direcciones se prueban:

| Lector | Escritor | Resultado | Qué lo exige |
|---|---|---|---|
| v2 | v1 | Compatible: `metodoPago` toma el default `null` | La regla BACKWARD del Registry |
| v1 | v2 | Compatible: el lector descarta `metodoPago` | Que el consumidor v1 siga activo; BACKWARD no lo revisa |
| monto `string` | v1 | Incompatible: `long` no se promueve a `string` | El Registry debe rechazarlo |

BACKWARD significa que un **lector nuevo** lee datos de un **escritor anterior**. No asegura, por sí
sola, que un lector viejo lea datos nuevos (eso es FORWARD). Agregar un campo opcional con default
cumple ambas, por eso el consumidor con lector v1 procesa eventos v2 sin reiniciarse.

Cambios y su efecto en BACKWARD:

| Cambio | BACKWARD |
|---|---|
| Agregar un campo con default | Permitido |
| Agregar un campo sin default | Rechazado: el lector nuevo no tiene valor para datos viejos |
| Quitar un campo | Permitido (el lector nuevo ignora el dato viejo) |
| `long` → `float` o `double` | Permitido: Avro promueve el tipo |
| `long` → `string` o `int` | Rechazado |
| Renombrar un campo sin `aliases` ni default | Rechazado |

### Cómo se demuestra

`scripts/schema-evolution.sh` corre contra el clúster kind (solo acepta contextos `kind-*`) y se detiene en
la primera comprobación que falle. Cada corrida deja las respuestas crudas en
`evidence/schema-evolution/<fecha-hora>/`:

| Paso | Qué comprueba | Evidencia |
|---|---|---|
| 1 | La compatibilidad efectiva de `ordenes.creadas-value` es BACKWARD | `registry-compatibilidad.json` |
| 2 | v1 está registrado; el productor con `ORDEN_ESQUEMA_VERSION=1` publica una orden y su mensaje lleva el id de v1 | `registry-v1.json`, `orden-v1.json`, `mensaje-v1.bin`, `cabecera-v1.txt` |
| 3 | v2 es compatible con la última versión y se registra | `registry-v2-compatibilidad.json`, `registry-v2.json` |
| 4 | El productor pasa a v2 (`kubectl set env`) y su orden lleva el id de v2 | `orden-v2.json`, `mensaje-v2.bin`, `cabecera-v2.txt` |
| 5 | El consumidor, con lector v1, publicó un `PagoProcesado` por orden, ninguna llegó a `ordenes.dlq` y su pod no cambió ni se reinició | `cobros.txt`, `consumidor-antes.txt`, `consumidor-despues.txt` |
| 6 | El esquema incompatible recibe 409 y la última versión sigue siendo v2 | `registry-incompatible.json`, `registry-ultima.json` |

- Sale con 0 si todo se cumplió, con 1 si una comprobación falló y con 2 si falta algo para empezar
  (herramientas, contexto, Deployment del productor, broker o pod del consumidor).
- `--sin-consumidor` hace todo menos el paso 5, que queda como pendiente en el resumen.
- Cambia el Deployment del productor: lo pone en v1 al empezar y lo deja en v2. Para volver:
  `kubectl set env deployment/productor-ordenes ORDEN_ESQUEMA_VERSION=1`.
- Se puede repetir: registrar un esquema que ya existe devuelve el mismo id y no crea otra versión.
- Llega al Registry y al productor con `kubectl port-forward` a un puerto local libre que elige kubectl.
- Al revisar la regla a mano: en Apicurio 3.3.6, `GET /config/ordenes.creadas-value` responde `NONE`
  cuando la regla es global. La regla que se aplica sale con `?defaultToGlobal=true`.

Comprobado fuera del clúster: con un Apicurio 3.3.6 local y `kubectl` y `grpcurl` simulados, incluidos los
casos de falla (sin BACKWARD, consumidor reiniciado, orden en la DLQ, id de esquema equivocado).
Corrida en el clúster, con el productor y el consumidor desplegados: los 6 pasos en `[OK]`, en
[`evidence/schema-evolution/20261215-094518/`](../evidence/schema-evolution/20261215-094518/)
(fila K7 de [`docs/evidencias.md`](../docs/evidencias.md)).

## Fixtures

`fixtures/` tiene un JSON y un `.bin` por ejemplo, con ids fijos:

| Fixture | Esquema escritor |
|---|---|
| `orden-creada-v1` | `OrdenCreada-v1.avsc` |
| `orden-creada-v2` | `OrdenCreada-v2.avsc` |
| `pago-procesado` | `PagoProcesado.avsc` |
| `orden-dlq-cobro` | `OrdenDLQ.avsc` |
| `orden-dlq-deserializacion` | `OrdenDLQ.avsc` |

- El JSON usa la codificación JSON de Avro: un valor de unión no nulo va envuelto con su tipo
  (`"metodoPago": {"string": "TARJETA"}`), y `bytes` va como texto con escapes `\u00XX`.
- El `.bin` es **solo el cuerpo Avro**, sin la cabecera de 5 bytes. Para armar un mensaje completo en
  una prueba: `0x00` + id de 4 bytes big-endian del Registry de esa prueba + el `.bin`.
- Prueba cruzada: el consumidor Go debe leer `orden-creada-v2.bin` con escritor v2 y lector v1 y
  obtener los mismos campos que `orden-creada-v1`; y su codificador debe producir exactamente el
  `.bin` a partir del JSON. Si los bytes difieren, uno de los dos lenguajes no sigue el esquema.
- `ordenId` de los fixtures de orden cumple la regla de `orden_id` determinista de `docs/contratos.md`.

Verificar o regenerar (desde `producer/`):

```bash
mvn test -Dtest=ContratoAvroTest                         # compara JSON, .bin y compatibilidad
mvn test -Dtest=ContratoAvroTest -Dfixtures.regenerar=true  # reescribe los .bin tras cambiar un JSON
```

## Decisiones acordadas

| Id | Decisión | Dónde se aplica |
|---|---|---|
| A1 | Formato Confluent por la API compatible de Apicurio | Serializador del productor y codec del consumidor; comprobado en el clúster |
| A2 | `fecha` como `string` ISO 8601 y `monto` como `long` en centavos | Esquemas `.avsc` y fixtures |
| A3 | Subject por tópico y productor sin autorregistro | `infra/install.sh` registra los esquemas; el productor usa `auto.register.schemas=false` |
| A4 | Campos de `PagoProcesado` (incluido `motivo` opcional) y de `OrdenDLQ` | Consumidor y fixtures |
