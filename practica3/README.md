# Práctica 3 — Ticketera: eventos de órdenes

Kafka con Strimzi (KRaft) en kind, eventos Avro registrados en Apicurio Registry e idempotencia con
Redis. El productor de Órdenes (Spring Boot) recibe `CrearOrden` por gRPC y publica `OrdenCreada`;
el consumidor de Pagos (Go) cobra una sola vez por orden y publica `PagoProcesado`.

Para empezar:

- Instalación completa en kind: [`infra/install.sh`](infra/install.sh).
- Documento técnico (flujo de eventos, instalación, verificación y fallas): [docs/runbook.md](docs/runbook.md).
- Nombres, puertos y variables: [docs/config-p3.md](docs/config-p3.md).
- Estado de las pruebas y evidencias: [docs/evidencias.md](docs/evidencias.md).

## Estructura

| Carpeta | Contenido |
|---|---|
| [proto/](proto/) | Contrato gRPC de `CrearOrden` |
| [schemas/](schemas/) | Esquemas Avro `.avsc`, fixtures y reglas de evolución |
| [producer/](producer/) | Productor de Órdenes en Spring Boot: `CrearOrden` por gRPC y `OrdenCreada` en Kafka |
| [consumer/](consumer/) | Consumidor de Pagos en Go: cobro idempotente con Redis y registro de cobros, DLQ y commit manual |
| `infra/` | Manifiestos de Kubernetes: Strimzi, Kafka, tópicos, Apicurio, Redis y aplicaciones |
| [scripts/](scripts/) | Instalación y pruebas (duplicados, evolución de esquema) |
| [docs/](docs/) | Contratos, diagramas, decisiones y runbook |
| `evidence/` | Salidas crudas de las pruebas |

## Contratos

- [docs/contratos.md](docs/contratos.md): `CrearOrden`, validación, errores y `orden_id`.
- [schemas/README.md](schemas/README.md): esquemas, formato en el cable, subjects, evolución y fixtures.
- [docs/particionamiento.md](docs/particionamiento.md): qué queda en orden con la clave `ordenId` y sus límites.

## Consumidor de Pagos

- [consumer/README.md](consumer/README.md): construcción, configuración, failpoints y contrato de despliegue.
- [docs/consumidor-idempotente.md](docs/consumidor-idempotente.md): flujo, estados en Redis y en el registro
  de cobros, recuperación ante caídas y diagnóstico.
- [docs/diagramas/secuencia-consumidor.png](docs/diagramas/secuencia-consumidor.png): diagrama de secuencia
  (fuente editable en draw.io: [secuencia-consumidor.drawio](docs/diagramas/secuencia-consumidor.drawio)).
- [docs/decisiones.md](docs/decisiones.md): matriz de decisiones del consumidor.
- [docs/evidencias.md](docs/evidencias.md): evidencias consolidadas y su estado.

## Pruebas

Prueba de duplicados: [scripts/publish-duplicates.sh](scripts/publish-duplicates.sh) publica el mismo
`OrdenCreada` 100 veces desde un Job en el clúster (detalles en
[producer/README.md](producer/README.md#herramienta-de-duplicados)).

Evolución de esquema: [scripts/schema-evolution.sh](scripts/schema-evolution.sh) comprueba que la regla es
BACKWARD, publica una orden con v1 y otra con v2 cambiando `ORDEN_ESQUEMA_VERSION` del productor, verifica
que el consumidor procesó las dos sin reiniciarse y que el Registry rechaza el esquema incompatible
(detalles en [schemas/README.md](schemas/README.md#cómo-se-demuestra)).

Prueba de duplicados del consumidor: [scripts/test-duplicates.sh](scripts/test-duplicates.sh) arma un
failpoint, publica 100 veces la misma orden, mata el pod antes del commit y comprueba que hubo exactamente
un cobro, un `PagoProcesado`, nada en la DLQ y Redis en `COMPLETADO`. Reintentos y DLQ:
[scripts/test-dlq.sh](scripts/test-dlq.sh).

Pruebas del contrato Avro y del productor, sin Kafka ni Registry:

```bash
cd producer && mvn test
```

Pruebas del consumidor, sin Kafka ni Redis (necesitan ~1,5 GB de memoria libre para compilar):

```bash
cd consumer && go vet ./... && go test ./...
```
