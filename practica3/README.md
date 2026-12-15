# Práctica 3 — Ticketera: eventos de órdenes

Kafka con Strimzi (KRaft) en kind, eventos Avro registrados en Apicurio Registry e idempotencia con
Redis. El productor de Órdenes (Spring Boot) recibe `CrearOrden` por gRPC y publica `OrdenCreada`;
el consumidor de Pagos (Go) cobra una sola vez por orden y publica `PagoProcesado`.

> En construcción. Cada integrante completa la sección de su parte en su PR.

## Estructura

| Carpeta | Contenido |
|---|---|
| [proto/](proto/) | Contrato gRPC de `CrearOrden` |
| [schemas/](schemas/) | Esquemas Avro `.avsc`, fixtures y reglas de evolución |
| [producer/](producer/) | Productor de Órdenes en Spring Boot: `CrearOrden` por gRPC y `OrdenCreada` en Kafka |
| `consumer/` | Consumidor de Pagos en Go |
| `infra/` | Manifiestos de Kubernetes: Strimzi, Kafka, tópicos, Apicurio, Redis y aplicaciones |
| [scripts/](scripts/) | Instalación y pruebas (duplicados, evolución de esquema) |
| [docs/](docs/) | Contratos, diagramas, decisiones y runbook |
| `evidence/` | Salidas crudas de las pruebas |

## Contratos

- [docs/contratos.md](docs/contratos.md): `CrearOrden`, validación, errores y `orden_id`.
- [schemas/README.md](schemas/README.md): esquemas, formato en el cable, subjects, evolución y fixtures.

## Pruebas

Prueba de duplicados: [scripts/publish-duplicates.sh](scripts/publish-duplicates.sh) publica el mismo
`OrdenCreada` 100 veces desde un Job en el clúster (detalles en
[producer/README.md](producer/README.md#herramienta-de-duplicados)).

Evolución de esquema: [scripts/schema-evolution.sh](scripts/schema-evolution.sh) comprueba que la regla es
BACKWARD, publica una orden con v1 y otra con v2 cambiando `ORDEN_ESQUEMA_VERSION` del productor, verifica
que el consumidor procesó las dos sin reiniciarse y que el Registry rechaza el esquema incompatible
(detalles en [schemas/README.md](schemas/README.md#cómo-se-demuestra)).

Pruebas del contrato Avro y del productor, sin Kafka ni Registry:

```bash
cd producer && mvn test
```
